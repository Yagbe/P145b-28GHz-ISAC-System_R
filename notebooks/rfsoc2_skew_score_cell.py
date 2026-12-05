# I/Q skew scoring. Runs on the RX (second RFSoC) in a new cell.
# Run rfsoc2_video_rx_pl_soft.py until it picks its CFO, interrupt it, then
# run this in the same kernel (uses isac, acquire, read_results, read_image,
# SOFT_BASE, header_errors). RATE / MIX / CFO stay as that cell set them.
#
# Enter the TX skew number you are testing. The cell scores N_FRAMES PL soft
# frames against the known pictures:
#   clean  = frames with magic, index and count all error-free
#   BER    = pixel bit error rate on frames whose header decoded
#   ck_ok  = frames whose checksum passed in the PL
# Lower BER is better. The checksum needs BER below about 2e-4.

import numpy as np
import video_link as vl

N_FRAMES = 20
# Known pixel bits of each TX picture (payload after the header).
REF_PIX = [vl.pack_payload(i)[vl.HEADER_BITS:vl.HEADER_BITS + 2 * vl.WIDTH * vl.HEIGHT]
           for i in range(vl.N_FRAMES)]
results = {}


def pixel_bits(img):
    p = np.asarray(img, dtype=np.uint8).reshape(-1)
    out = np.empty(2 * p.size, dtype=np.uint8)
    out[0::2] = (p >> 1) & 1
    out[1::2] = p & 1
    return out


def score(label):
    clean = ck_ok = n_ber = 0
    hdr, corr, bit_err, bit_seen = [], [], 0, 0
    for _ in range(N_FRAMES):
        secs, done = acquire(isac)
        if not done:
            hdr.append(48)  # timed out: count every header bit as wrong
            continue
        res = read_results(isac)
        h = header_errors(res)
        hdr.append(h)
        corr.append(float(res["corr_power"]))
        clean += h == 0
        ck_ok += bool(res["checksum_ok"])
        idx = int(res["frame_index"])
        if res["magic_ok"] and idx < vl.N_FRAMES and res["soft_image_valid"]:
            rx = pixel_bits(read_image(isac, SOFT_BASE))
            bit_err += int(np.count_nonzero(rx ^ REF_PIX[idx]))
            bit_seen += rx.size
            n_ber += 1
    if not corr or max(corr) < 1e9:
        print("NO SIGNAL: correlation is ~0. The receiver is not locked to the TX.")
        print("Re-run rfsoc2_video_rx_pl_soft.py, wait until it prints 'Keeping mix',")
        print("then Kernel -> Interrupt and run THIS cell again. Do not change the TX skew.")
    ber = bit_err / bit_seen if bit_seen else float("nan")
    results[label] = dict(clean=clean, hdr=float(np.mean(hdr)), ber=ber, n_ber=n_ber,
                          ck_ok=ck_ok, corr=float(np.mean(corr)) if corr else 0.0)
    return results[label]


def table():
    def key(item):
        r = item[1]
        return (-r["ck_ok"], r["ber"] if r["ber"] == r["ber"] else 9.0, -r["clean"])
    print("\n  skew   clean/%d  hdr_err  pixel BER (frames)  ck_ok   corr" % N_FRAMES)
    for label, r in sorted(results.items(), key=key):
        print("  %5s   %5d    %5.2f   %9.5f (%2d)      %3d   %.3g"
              % (label, r["clean"], r["hdr"], r["ber"], r["n_ber"], r["ck_ok"], r["corr"]))


print("Set a skew on the TX cell first, then type the same number here.")
while True:
    s = input("TX skew you just set (blank = finish): ").strip()
    if s in ("", "q", "Q"):
        break
    r = score(s)
    print("skew %s: clean %d/%d  hdr_err %.2f  pixel BER %.5f over %d frames  ck_ok %d  corr %.3g"
          % (s, r["clean"], N_FRAMES, r["hdr"], r["ber"], r["n_ber"], r["ck_ok"], r["corr"]), flush=True)
    table()
isac.write(REG["CTRL"], 0)
table()
