# Video bit-error map and raw I/Q recording. Diagnostic, runs on the RX (second RFSoC).
#
# Run after rfsoc2_video_rx_pl_soft.py has locked and been interrupted, in the
# same kernel (uses isac, period, cfo_bins, acquire, read_results, read_image,
# read_delay, grab). TX: rfsoc1_video_tx_onefclk.py.
#
# Each arm reads the PL decode (header registers + SOFT image) and compares it
# with the known transmitted bits. Needs artifacts/video_rom_payload.npz next
# to video_link.py on the RX board. The reference is whichever of the eight
# ROM pictures has the fewest pixel differences; it is only used for counting
# errors, never shown as a received picture.
#
# Prints:
#   BER per arm, per data symbol, per IF band, worst subcarriers
#   repeat test: how often the same bit fails across arms of one picture
#   majority vote across arms of one picture -> checksum (combining test)
# Saves /home/xilinx/p145b_error_map_<time>.npz with the decoded bits and one
# raw DMA grab per arm.
import os
import sys
import time
import numpy as np
import video_link as vl

N_ARMS = 60
SAVE_RAW = True

_inner_used = np.flatnonzero(vl.INNER)
_bin_of_carrier = vl.BINS[_inner_used]
_bin_signed = np.where(_bin_of_carrier >= vl.NFFT // 2, _bin_of_carrier - vl.NFFT, _bin_of_carrier)
_fs_ofdm = 1720.32  # MHz, RFDC Fs 3440.64 / 2
_if_mhz = vl.TX_MIX / float(1 << 32) * _fs_ofdm + _bin_signed * _fs_ofdm / vl.NFFT
_n_known = vl.HEADER_BITS + 2 * vl.WIDTH * vl.HEIGHT
_bit = np.arange(_n_known)
_sym = _bit // (2 * vl.N_DATA)
_car = (_bit % (2 * vl.N_DATA)) // 2
# The TX ROM pictures differ from render_frame by ~500-750 pixels, so the
# reference bits come from the payload decoded from tx_video_*.mem.
_rom_path = next(os.path.join(p, "video_rom_payload.npz") for p in sys.path
                 if os.path.isfile(os.path.join(p, "video_rom_payload.npz")))
_rom = np.load(_rom_path)
_REF_BITS = _rom["bits"][:, :_n_known].astype(np.uint8)
_REF_IMG = _rom["img"]


def _two_taps(profile):
    """Strongest tap and the strongest other tap >= 5 bins away (bins, amplitude ratio)."""
    p = np.asarray(profile, dtype=np.float64)
    a = int(np.argmax(p))
    q = p.copy()
    q[max(0, a - 4):a + 5] = 0.0
    b = int(np.argmax(q))
    return a, b, float(np.sqrt(q[b] / (p[a] + 1e-30)))


# Rebuild the received bit stream: 48 header bits (magic, index, count,
# checksum) followed by 2 bits per pixel.
def _rx_bits(res, img):
    hdr = []
    for value, n in ((res["magic"], 16), (res["frame_index"], 8),
                     (res["hdr_count"], 8), (res["check_rx"], 16)):
        hdr.extend(((int(value) >> s) & 1) for s in range(n - 1, -1, -1))
    pix = img.reshape(-1).astype(np.uint8)
    pb = np.empty(pix.size * 2, dtype=np.uint8)
    pb[0::2] = (pix >> 1) & 1
    pb[1::2] = pix & 1
    return np.concatenate([np.asarray(hdr, dtype=np.uint8), pb])


rows = []
raw_i, raw_q = [], []
t_start = time.time()
for arm in range(N_ARMS):
    secs, done = acquire(isac)
    res = read_results(isac)
    if not done or not res["soft_image_valid"]:
        print("arm %2d  no soft image" % arm)
        continue
    img = read_image(isac, SOFT_BASE)
    bits = _rx_bits(res, img)
    ref_k = int(np.argmin([(img != _REF_IMG[k]).sum() for k in range(vl.N_FRAMES)]))
    err = bits != _REF_BITS[ref_k]
    prof = read_delay(isac)
    tap_a, tap_b, tap_ratio = _two_taps(prof)
    rows.append(dict(
        bits=bits, err=err, ref=ref_k, s2=res["s2_over_s1"],
        delay=res["peak_delay_bin"], corr=float(res["corr_power"]),
        ck=bool(res["checksum_ok"]), t=time.time() - t_start,
        prof=prof, tap_sep=tap_a - tap_b, tap_ratio=tap_ratio,
    ))
    if SAVE_RAW:
        ii, qq = grab()
        raw_i.append(ii)
        raw_q.append(qq)
    print("arm %2d  pic %d  bit errors %4d / %d  (hdr %d)  s2=%.3f delay=%s  2nd tap %+d bins %.2f  ck=%s" % (
        arm, ref_k, int(err.sum()), _n_known, int(err[:48].sum()),
        res["s2_over_s1"] or -1, res["peak_delay_bin"], tap_a - tap_b, tap_ratio,
        res["checksum_ok"]), flush=True)

if not rows:
    raise RuntimeError("no decoded arms")

E = np.stack([r["err"] for r in rows]).astype(np.float64)
refs = np.array([r["ref"] for r in rows])
print("\n=== %d arms, mean BER %.4f, median errors/frame %d, checksum-valid %d" % (
    len(rows), E.mean(), int(np.median(E.sum(1))), sum(r["ck"] for r in rows)))

seps = np.array([r["tap_sep"] for r in rows])
ratios = np.array([r["tap_ratio"] for r in rows])
print("I/Q offset check: second tap median %+d bins from the main tap, median amplitude %.2f of main" % (
    int(np.median(seps)), float(np.median(ratios))))
print("\nBER per data symbol (header+pixels fill symbols 1..%d):" % (_sym.max() + 1),
      np.round([E[:, _sym == s].mean() for s in range(_sym.max() + 1)], 4))

edges = np.linspace(_if_mhz.min(), _if_mhz.max() + 1e-6, 9)
car_ber = np.array([E[:, _car == c].mean() if np.any(_car == c) else np.nan for c in range(vl.N_DATA)])
print("\nBER per IF band:")
for a, b in zip(edges[:-1], edges[1:]):
    sel = (_if_mhz >= a) & (_if_mhz < b)
    print("  %6.1f-%6.1f MHz  %.4f" % (a, b, np.nanmean(car_ber[sel])))

worst = np.argsort(np.nan_to_num(car_ber, nan=-1))[::-1][:15]
print("\nworst subcarriers (carrier, IF MHz, BER):")
for c in worst:
    print("  %3d  %6.1f  %.3f" % (c, _if_mhz[c], car_ber[c]))
top_share = np.sort(np.nan_to_num(E.sum(0)))[::-1]
print("share of all errors on the worst 5%% of bit positions: %.2f" % (
    top_share[: max(1, top_share.size // 20)].sum() / max(1.0, top_share.sum())))

print("\nRepeat test and majority vote (one picture at a time):")
for k in range(vl.N_FRAMES):
    sel = refs == k
    n = int(sel.sum())
    if n < 3:
        continue
    Ek = E[sel]
    per_bit = Ek.mean(0)
    always = int(np.sum(per_bit >= 0.9))
    sometimes = int(np.sum((per_bit > 0) & (per_bit < 0.9)))
    vote = (np.stack([rows[i]["bits"] for i in np.flatnonzero(sel)]).sum(0) * 2 > n).astype(np.uint8)
    full = np.concatenate([vote, np.zeros(vl.PAYLOAD_BITS - _n_known, dtype=np.uint8)])
    ok = vl.unpack_payload(full, require_checksum=True)
    print("  pic %d  arms %2d  bits failing >=90%% of arms %3d  bits failing sometimes %4d  "
          "vote errors %3d  vote checksum %s" % (
              k, n, always, sometimes, int((vote != _REF_BITS[k]).sum()),
              "PASS" if ok is not None and ok[0] == k else "fail"))

stamp = time.strftime("%Y%m%d_%H%M%S")
out = "/home/xilinx/p145b_error_map_%s.npz" % stamp
np.savez_compressed(
    out,
    bits=np.stack([r["bits"] for r in rows]), err=E.astype(np.uint8), ref=refs,
    s2=np.array([r["s2"] or np.nan for r in rows]), delay=np.array([r["delay"] for r in rows]),
    corr=np.array([r["corr"] for r in rows]), ck=np.array([r["ck"] for r in rows]),
    t=np.array([r["t"] for r in rows]), if_mhz=_if_mhz,
    prof=np.stack([r["prof"] for r in rows]), tap_sep=seps, tap_ratio=ratios,
    raw_i=np.stack(raw_i) if raw_i else np.zeros(0), raw_q=np.stack(raw_q) if raw_q else np.zeros(0),
    period=int(period), cfo_bins=float(cfo_bins), tx_skew=2,
)
print("\nsaved", out)
