# ---- ISAC live receiver: video + 1D delay sensing (cm) + QPSK ----
# Runs on the RX board (second RFSoC). Restart the kernel before pasting.
#
# Bitstream: p145b_wideband_iq_rx_isac_SOFT.bit (+ .hwh), version 0x15AC0003.
# Same bitstream and FPGA decode as rfsoc2_video_rx_pl_soft.py.
# TX board: rfsoc1_video_tx_onefclk.py + p145b_wideband_iq_pl_mod_video_onefclk_plsys.bit.
# Clocking (Path A): shared 10 MHz into both CLK IN, CASPER LMK + LMX at 491.52 MHz.
#
# The FPGA builds a 512-bin delay profile (|IFFT(H)|^2) and a difference
# against a stored baseline on every capture. This cell reads those BRAMs
# and converts the delay axis to centimeters.
#
# Left   = picture decoded in the FPGA (title: checksum valid, soft, or waiting)
# Middle = QPSK from a separate DMA capture, not the same capture as the picture
# Right  = delay profile and DIFF vs baseline, in excess bistatic path (cm)
#
# The first capture after the CFO search is stored as the empty-scene baseline.
# Then place or remove a still object and watch the DIFF peak.
# Kernel -> Interrupt stops the loop.

import os
import sys
import time
import io
import numpy as np
from IPython.display import Image, display, update_display
from pynq import Overlay, allocate
import xrfdc
import xrfclk
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

_CANDIDATES = [
    "/home/xilinx/jupyter_notebooks/jupyter_notebooks/ISAC_OFDM_Reciever_p145b",
    "/home/xilinx/jupyter_notebooks/p145b_wideband",
    "/home/xilinx/jupyter_notebooks/jupyter_notebooks/p145b_wideband",
]
BIT_NAME = "p145b_wideband_iq_rx_isac_SOFT.bit"
BIT_DIR = next((p for p in _CANDIDATES if os.path.isfile(p + "/" + BIT_NAME)), None)
if BIT_DIR is None:
    raise RuntimeError(
        BIT_NAME + " missing — copy .bit and .hwh from repo bitstream/ into "
        + " or ".join(_CANDIDATES)
    )
BIT = BIT_DIR + "/" + BIT_NAME
for folder in _CANDIDATES + [os.getcwd(), BIT_DIR]:
    if folder not in sys.path:
        sys.path.insert(0, folder)

import isac_range
import video_link

USE_PATH_A_CASPER = True
RFDC_REF_MHZ = 491.52
RFDC_FS_MHZ = 3440.64
PERIOD = 20480
TX_MIX = 1565943398
FRAME = 20480
VERSION_EXPECT = 0x15AC0003
DELAY_ZERO_BIN = 256
LIVE_SLEEP_S = 0.05
LAG_HI_FIT = 45000
# Plot zoom around the DIFF peak (+/- this many cm of excess path).
ZOOM_HALF_CM = 400.0
SET_BASELINE_ON_FIRST = True

CASPER_LMK_REGS = [0x000090,0x000010,0x000200,0x000306,0x0004D0,0x00055B,0x000600,0x000C51,0x000D04,0x01006A,0x010155,0x010255,0x010301,0x010422,0x010500,0x010673,0x010703,0x01086A,0x010955,0x010A55,0x010B00,0x010C22,0x010D00,0x010EF0,0x010F30,0x01106A,0x011155,0x011255,0x011301,0x011422,0x011500,0x011673,0x011703,0x01186A,0x011955,0x011A55,0x011B01,0x011C22,0x011D00,0x011E72,0x011F03,0x012074,0x012155,0x012255,0x012301,0x012422,0x012500,0x012670,0x012733,0x01286A,0x012955,0x012A55,0x012B00,0x012C22,0x012D00,0x012EF0,0x012F30,0x01306A,0x013155,0x013255,0x013301,0x013422,0x013500,0x013673,0x013703,0x013800,0x013903,0x013A01,0x013B40,0x013C00,0x013D01,0x013E03,0x013F02,0x014009,0x014100,0x014200,0x014331,0x0144FF,0x01457F,0x01461B,0x01470A,0x014802,0x014942,0x014A06,0x014B26,0x014C00,0x014D00,0x014EC0,0x014F7F,0x015011,0x015102,0x015200,0x015300,0x01540C,0x015500,0x01567D,0x015703,0x0158C0,0x015900,0x015AC0,0x015BDA,0x015C20,0x015D00,0x015E00,0x015F0B,0x016000,0x016119,0x016244,0x016300,0x016400,0x0165A0,0x0171AA,0x017202,0x017C15,0x017D33,0x016600,0x016700,0x0168C0,0x016959,0x016A20,0x016B00,0x016C00,0x016D00,0x016E13,0x017300,0x018200,0x018300,0x018400,0x018500,0x018800,0x018900,0x018A00,0x018B00,0x1FFD00,0x1FFE00,0x1FFF53]
LMX_491_REGS = [0x700000,0x6F0000,0x6E0000,0x6D0000,0x6C0000,0x6B0000,0x6A0000,0x690021,0x680000,0x670000,0x663F80,0x650011,0x640000,0x630000,0x620200,0x610888,0x600000,0x5F0000,0x5E0000,0x5D0000,0x5C0000,0x5B0000,0x5A0000,0x590000,0x580000,0x570000,0x560000,0x55D300,0x540001,0x530000,0x521E00,0x510000,0x506666,0x4F0026,0x4E00E5,0x4D0000,0x4C000C,0x4B0940,0x4A0000,0x49003F,0x480001,0x470081,0x46C350,0x450000,0x4403E8,0x430000,0x4201F4,0x410000,0x401388,0x3F0000,0x3E0322,0x3D00A8,0x3C0000,0x3B0001,0x3A8001,0x390020,0x380000,0x370000,0x360000,0x350000,0x340820,0x330080,0x320000,0x314180,0x300300,0x2F0300,0x2E07FC,0x2DC0DF,0x2C1F20,0x2B0000,0x2A0000,0x290000,0x280000,0x270001,0x260000,0x250104,0x240140,0x230004,0x220000,0x211E21,0x200393,0x1F43EC,0x1E318C,0x1D318C,0x1C0488,0x1B0002,0x1A0DB0,0x190624,0x18071A,0x17007C,0x160001,0x150401,0x14C848,0x1327B7,0x120064,0x110117,0x100080,0x0F064F,0x0E1E40,0x0D4000,0x0C5001,0x0B00A8,0x0A10D8,0x090604,0x082000,0x0740B2,0x06C802,0x0500C8,0x040C43,0x030642,0x020500,0x010809,0x00241C]

REG = dict(
    CTRL=0x00, STATUS=0x04, LAG=0x08, RATE=0x0C, MIX=0x10, FRAME_ID=0x14,
    CPE_SHIFT=0x18, PEAK_DELAY=0x1C, PEAK_PWR=0x20, CHECKSUM=0x24,
    LAG_LO=0x28, LAG_HI=0x2C, MAG_HI=0x30, MAG_LO=0x34, COARSE=0x38,
    CAP_CNT=0x3C, CAP_IDX=0x40, CAP_BEATS=0x44, COUNTS=0x48, MAGIC=0x4C,
    S1_HI=0x50, S1_LO=0x54, S2_HI=0x58, S2_LO=0x5C, DEC_COUNTS=0x60,
    DIFF_MAX_BIN=0x64, DIFF_MAX=0x68, DIFF_MIN_BIN=0x6C, DIFF_MIN=0x70,
    VERSION=0x74, GUARD=0x78, SOFT_INFO=0x7C,
)
IMG_BASE = 0x2000
SOFT_BASE = 0x3000
DELAY_BASE = 0x4000
DIFF_BASE = 0x5000
CTRL_STRICT, CTRL_ARM, CTRL_SET_BASELINE = 2, 4, 8
STATUS_BITS = [
    "busy", "front_valid", "cap_complete", "cap_valid", "iq_mismatch",
    "start_mismatch", "gap", "timeout", "overflow", "map_valid", "magic_ok",
    "checksum_ok", "image_valid", "baseline_valid", "fit_err", "cpe_zero",
]


def set_path_a_casper_clocks():
    if xrfclk.lmk_devices == [] or xrfclk.lmx_devices == []:
        xrfclk.xrfclk._find_devices()
    for lmk in xrfclk.lmk_devices:
        xrfclk.xrfclk._write_LMK_regs(CASPER_LMK_REGS, lmk)
    for lmx in xrfclk.lmx_devices:
        xrfclk.xrfclk._write_LMX_regs(LMX_491_REGS, lmx)
    print(
        "Path A CASPER: LMK+LMX491.52  ref=%.2f  Fs=%.2f  — PLL LEDs ON?"
        % (RFDC_REF_MHZ, RFDC_FS_MHZ),
        len(xrfclk.lmk_devices), "LMK", len(xrfclk.lmx_devices), "LMX",
    )


def setup_real_adc(rfdc, tile_index, block_index, ref_mhz, fs_mhz):
    tile = rfdc.adc_tiles[tile_index]
    block = tile.blocks[block_index]
    if block_index == 0:
        tile.DynamicPLLConfig(1, float(ref_mhz), float(fs_mhz))
    block.NyquistZone = 1
    block.MixerSettings = {
        "CoarseMixFreq": xrfdc.COARSE_MIX_BYPASS,
        "EventSource": xrfdc.EVNT_SRC_TILE,
        "FineMixerScale": xrfdc.MIXER_SCALE_1P0,
        "Freq": 0.0,
        "MixerMode": xrfdc.MIXER_MODE_R2R,
        "MixerType": xrfdc.MIXER_TYPE_COARSE,
        "PhaseOffset": 0.0,
    }
    block.UpdateEvent(xrfdc.EVENT_MIXER)
    tile.SetupFIFO(True)


def status(isac):
    st = isac.read(REG["STATUS"])
    out = {n: bool((st >> k) & 1) for k, n in enumerate(STATUS_BITS)}
    out["state"] = (st >> 16) & 0xFF
    return out


def mix_word(period, neg_mix, cfo_bins):
    mix = int(round(TX_MIX * float(FRAME) / float(period))) & 0xFFFFFFFF
    if neg_mix:
        mix = (-mix) & 0xFFFFFFFF
    step = int(round(float(cfo_bins) * float(1 << 32) / float(FRAME)))
    return (mix + step) & 0xFFFFFFFF


def configure(isac, period, neg_mix=False, cfo_bins=0):
    period = float(period)
    rate = int(round(period / float(FRAME) * (1 << 32))) & 0xFFFFFFFF
    if rate == 0:
        rate = 0xFFFFFFFF
    mix = mix_word(period, neg_mix, cfo_bins)
    isac.write(REG["CTRL"], 0)
    isac.write(REG["RATE"], rate)
    isac.write(REG["MIX"], mix)
    isac.write(REG["LAG_LO"], 0)
    isac.write(REG["LAG_HI"], LAG_HI_FIT)
    isac.write(REG["GUARD"], 6)
    return rate, mix


def acquire(isac, set_baseline=False, timeout_s=8.0):
    ctrl = CTRL_STRICT | CTRL_ARM | (CTRL_SET_BASELINE if set_baseline else 0)
    isac.write(REG["CTRL"], ctrl)
    t0 = time.time()
    time.sleep(0.02)
    while status(isac)["busy"] and time.time() - t0 < timeout_s:
        time.sleep(0.02)
    return time.time() - t0, not status(isac)["busy"]


def read_results(isac):
    r = {k: isac.read(v) for k, v in REG.items()}
    st = status(isac)
    soft = r["SOFT_INFO"]
    s1 = (r["S1_HI"] << 32) | r["S1_LO"]
    s2 = (r["S2_HI"] << 32) | r["S2_LO"]
    dmax = r["DIFF_MAX"]
    if dmax >= (1 << 31):
        dmax -= (1 << 32)
    return {
        "status": st,
        "lag": r["LAG"],
        "corr_power": (r["MAG_HI"] << 32) | r["MAG_LO"],
        "frame_index": r["FRAME_ID"] & 0xFF,
        "shown_image_index": (r["FRAME_ID"] >> 16) & 0xFF,
        "magic": r["MAGIC"] & 0xFFFF,
        "hdr_count": (r["MAGIC"] >> 16) & 0xFF,
        "coarse_lag": r["COARSE"],
        "peak_delay_bin": r["PEAK_DELAY"],
        "peak_power": r["PEAK_PWR"],
        "diff_max_bin": r["DIFF_MAX_BIN"],
        "diff_max": dmax,
        "check_rx": (r["CHECKSUM"] >> 16) & 0xFFFF,
        "check_calc": r["CHECKSUM"] & 0xFFFF,
        "checksum_ok": st["checksum_ok"],
        "magic_ok": st["magic_ok"],
        "image_valid": st["image_valid"],
        "soft_image_valid": bool(soft & 1),
        "soft_pix_count": (soft >> 1) & 0x7FFF,
        "soft_image_counter": (soft >> 16) & 0xFFFF,
        "checksum_valid_frames": r["DEC_COUNTS"] >> 16,
        "magic_valid_frames": r["DEC_COUNTS"] & 0xFFFF,
        "frames_processed": r["COUNTS"] & 0xFFFF,
        "s2_over_s1": (round(s2 / s1, 4) if s1 else None),
        "baseline_valid": st["baseline_valid"],
        "map_valid": st["map_valid"],
    }


def read_image(isac, base):
    # 64x36 picture, 2-bit pixels, one pixel in the low bits of each byte.
    words = np.array([isac.read(base + 4 * w) for w in range(576)], dtype=np.uint32)
    pix = np.stack([(words >> (8 * k)) & 0x3 for k in range(4)], axis=1).reshape(-1)
    return pix.reshape(36, 64)


def read_delay(isac):
    return np.array([isac.read(DELAY_BASE + 4 * d) for d in range(512)], dtype=np.float64)


def read_diff(isac):
    # DIFF words are signed 32-bit.
    raw = np.array([isac.read(DIFF_BASE + 4 * d) for d in range(512)], dtype=np.uint32)
    signed = raw.astype(np.int64)
    signed[signed >= (1 << 31)] -= (1 << 32)
    return signed.astype(np.float64)


def ham16(word, ref=0xA55A):
    return bin((int(word) ^ int(ref)) & 0xFFFF).count("1")


def locked(res):
    return bool(res.get("magic_ok")) and int(res.get("frame_index", 99)) < 8


def bits_off(value, target, nbits):
    return bin((int(value) ^ int(target)) & ((1 << nbits) - 1)).count("1")


def header_errors(res):
    idx = int(res.get("frame_index", 255)) & 0xFF
    idx_off = min(bits_off(idx, k, 8) for k in range(8))
    return (
        ham16(res.get("magic", 0))
        + idx_off
        + bits_off(res.get("hdr_count", 255), 8, 8)
    )


def rank_res(res):
    st = res.get("status") or {}
    if not st.get("cap_valid") or st.get("fit_err") or not st.get("front_valid"):
        return (0, 0, -99, -9999, 0, 0)
    delay = int(res.get("peak_delay_bin", 9999)) if st.get("map_valid") else 9999
    delay_score = -abs(delay - DELAY_ZERO_BIN)
    if abs(delay - DELAY_ZERO_BIN) > 40:
        delay_score -= 500
    sratio = res.get("s2_over_s1")
    s_milli = -int(round(1000.0 * sratio)) if sratio is not None else -1000
    return (
        1 if res.get("checksum_ok") else 0,
        1 if locked(res) else 0,
        -header_errors(res),
        delay_score,
        s_milli,
        int(res.get("corr_power") or 0),
    )


def grab(n_samples=32768):
    ib = allocate(shape=(n_samples,), dtype=np.int16)
    qb = allocate(shape=(n_samples,), dtype=np.int16)
    ol.capture_gpio.mmio.write(0x0, 0)
    time.sleep(0.02)
    ol.dma_i.recvchannel.transfer(ib)
    ol.dma_q.recvchannel.transfer(qb)
    ol.capture_gpio.mmio.write(0x0, 1)
    t0 = time.time()
    while time.time() - t0 < 2.0:
        if (not ol.dma_i.recvchannel.running) and (not ol.dma_q.recvchannel.running):
            break
        time.sleep(0.02)
    ol.capture_gpio.mmio.write(0x0, 0)
    ii = np.array(ib, copy=True)
    qq = np.array(qb, copy=True)
    ib.freebuffer()
    qb.freebuffer()
    return ii, qq


_CLOUD_ORIENT = {}


def quick_cloud(period, cfo_bins):
    """Equalize one DMA capture in Python for the plot. The FPGA decode does not use it."""
    ii, qq = grab()
    head = video_link.FRAME + video_link.SPS
    # First call only: search mixer sign, conjugate and CFO, then reuse them.
    if not _CLOUD_ORIENT:
        best_o = None
        for sign in (1.0, -1.0):
            mixed = video_link._sense_mix(ii, qq, period, sign=sign)
            for flip in (False, True):
                base = np.conj(mixed) if flip else mixed
                for c in sorted({float(cfo_bins), -float(cfo_bins), 0.0}
                                | {float(cfo_bins) + d for d in (-1.0, -0.5, 0.5, 1.0)}
                                | {-float(cfo_bins) + d for d in (-1.0, -0.5, 0.5, 1.0)}):
                    cand = video_link._apply_cfo(base, c) if c else base
                    sc, _lag, _mag = video_link._score_body(cand[:head])
                    if best_o is None or sc > best_o[0]:
                        best_o = (sc, sign, flip, c)
        mixed = video_link._sense_mix(ii, qq, period, sign=best_o[1])
        base = np.conj(mixed) if best_o[2] else mixed
        best_c = (None, best_o[3])
        for c in np.arange(best_o[3] - 1.5, best_o[3] + 1.51, 0.25):
            cand = video_link._apply_cfo(base, c) if c else base
            sc, lag, _m = video_link._score_body(
                cand[: cand.size - video_link.FRAME + video_link.CP + video_link.NFFT]
            )
            if sc < 8.0:
                continue
            for dt in range(-6, 7, 2):
                rec = video_link.equalize_frame(cand, int(lag) - video_link.CP + dt)
                if rec is not None and rec.get("evm") is not None and (
                    best_c[0] is None or rec["evm"] < best_c[0]
                ):
                    best_c = (rec["evm"], float(c))
        _CLOUD_ORIENT.update(sign=best_o[1], conj=best_o[2], cfo=best_c[1])
        print(
            "constellation path: mix sign %+d conj %s cfo %+.2f (score %.1f, EVM %s)"
            % (
                best_o[1],
                best_o[2],
                best_c[1],
                best_o[0],
                "-" if best_c[0] is None else "%.3f" % best_c[0],
            ),
            flush=True,
        )
    mixed = video_link._sense_mix(ii, qq, period, sign=_CLOUD_ORIENT["sign"])
    wave = video_link._sense_stretch(mixed, period, method="linear")
    if _CLOUD_ORIENT["conj"]:
        wave = np.conj(wave)
    if _CLOUD_ORIENT["cfo"]:
        wave = video_link._apply_cfo(wave, _CLOUD_ORIENT["cfo"])
    score, body_lag, _mag = video_link._score_body(
        wave[: wave.size - video_link.FRAME + video_link.CP + video_link.NFFT]
    )
    if score < 8.0:
        return None, None
    start0 = int(body_lag) - video_link.CP
    best = None
    for dt in range(-8, 9):
        rec = video_link.equalize_frame(wave, start0 + dt)
        if rec is None or rec.get("cloud_post") is None or rec.get("evm") is None:
            continue
        if best is None or rec["evm"] < best[0]:
            best = (rec["evm"], np.asarray(rec["cloud_post"]))
    if best is None:
        return None, None
    return best[1], best[0]


def image_title(res):
    ck = ham16(res.get("check_rx", 0), res.get("check_calc", 0))
    if res.get("checksum_ok") or res.get("image_valid"):
        tag = "CHECKSUM VALID"
    elif res.get("soft_image_valid"):
        tag = "SOFT (unverified)"
    else:
        tag = "waiting"
    return (
        "%s\nham %d  idx %d  cnt %d  ck_ham %d"
        % (tag, ham16(res["magic"]), res["frame_index"], res["hdr_count"], ck)
    )


def render(isac, res, period, secs, cloud=None, evm=None):
    st = res["status"]
    axis_cm = isac_range.delay_axis_cm(monostatic=False)
    notes = isac_range.resolution_notes()
    fig, ax = plt.subplots(1, 3, figsize=(13.5, 4.2))

    # video panel
    if res["soft_image_valid"] or res.get("image_valid"):
        base = IMG_BASE if res.get("image_valid") and res.get("checksum_ok") else SOFT_BASE
        ax[0].imshow(read_image(isac, base), cmap="gray", vmin=0, vmax=3, interpolation="nearest")
    else:
        ax[0].text(0.5, 0.5, "waiting for PL video", ha="center", va="center")
    ax[0].set_title(image_title(res))
    ax[0].axis("off")

    # constellation panel (separate DMA capture)
    if cloud is not None and np.size(cloud):
        ax[1].scatter(np.real(cloud), np.imag(cloud), s=3, alpha=0.35, c="#1a5f9e", linewidths=0)
        for z in video_link.QPSK:
            ax[1].plot(np.real(z), np.imag(z), "rx", ms=8, mew=1.4)
        lim = max(1.8, float(np.percentile(np.abs(cloud), 98)) * 1.15)
        ax[1].set_xlim(-lim, lim)
        ax[1].set_ylim(-lim, lim)
        ax[1].set_aspect("equal")
        ax[1].axhline(0, color="k", lw=0.4)
        ax[1].axvline(0, color="k", lw=0.4)
        ax[1].set_title("QPSK EVM %s\n(separate DMA grab)" % ("-" if evm is None else "%.3f" % evm))
        ax[1].grid(True, alpha=0.3)
    else:
        ax[1].text(0.5, 0.5, "constellation on the next grab", ha="center", va="center")
        ax[1].set_title("QPSK")
    ax[1].set_xlabel("I")
    ax[1].set_ylabel("Q")

    # delay profile and DIFF panel
    if res.get("map_valid"):
        dly = read_delay(isac)
        dif = read_diff(isac) if res.get("baseline_valid") else None
        dly_db = 10.0 * np.log10(np.maximum(dly, 1.0))
        ax[2].plot(axis_cm, dly_db - np.max(dly_db), color="#444444", lw=1.0, label="delay")
        peak_bin = int(res["peak_delay_bin"])
        peak = isac_range.peak_readout(peak_bin, res.get("peak_power"))
        ax[2].axvline(0.0, color="k", lw=0.6, ls=":")
        ax[2].axvline(peak["excess_bistatic_cm"], color="#c0392b", lw=1.0, label="peak")
        if dif is not None:
            ax2b = ax[2].twinx()
            ax2b.plot(axis_cm, dif, color="#1a5f9e", lw=1.0, alpha=0.85, label="DIFF")
            dbin = int(res.get("diff_max_bin", peak_bin))
            dcm = isac_range.excess_bistatic_cm(dbin)
            ax2b.axvline(dcm, color="#1a5f9e", lw=0.8, ls="--")
            ax2b.set_ylabel("DIFF (PL counts)")
            zoom_c = dcm
        else:
            zoom_c = peak["excess_bistatic_cm"]
        ax[2].set_xlim(zoom_c - ZOOM_HALF_CM, zoom_c + ZOOM_HALF_CM)
        ax[2].set_xlabel("excess bistatic path (cm)")
        ax[2].set_ylabel("delay power (dB vs peak)")
        ax[2].set_title(
            "1D sensing  peak bin %d\n"
            "excess %.0f cm | mono-eq %.0f cm\n"
            "bin≈%.0f cm  resol≈%.0f cm mono"
            % (
                peak_bin,
                peak["excess_bistatic_cm"],
                peak["mono_equivalent_cm"],
                notes["bin_spacing_bistatic_cm"],
                notes["resolution_mono_cm"],
            )
        )
        ax[2].grid(True, alpha=0.3)
    else:
        ax[2].text(0.5, 0.5, "no delay map yet", ha="center", va="center")
        ax[2].set_title("1D sensing")

    fig.suptitle(
        "ISAC LIVE (SOFT)  period %.0f  %.2fs  corr %.3g  magic_ok %s  baseline %s"
        % (
            period,
            secs,
            float(res["corr_power"]),
            st["magic_ok"],
            "yes" if res.get("baseline_valid") else "no",
        ),
        fontsize=11,
    )
    fig.tight_layout()
    buf = io.BytesIO()
    fig.savefig(buf, format="png", dpi=100)
    plt.close(fig)
    return Image(data=buf.getvalue())


def report(tag, res, secs, done):
    peak = (
        isac_range.peak_readout(res["peak_delay_bin"], res.get("peak_power"))
        if res.get("map_valid")
        else None
    )
    return (
        "  %s  %.2fs%s  magic_ok=%s ck_ham=%d s2=%s delay=%s excess_cm=%s corr=%.3g base=%s"
        % (
            tag,
            secs,
            "" if done else " TIMEOUT",
            res["magic_ok"],
            ham16(res.get("check_rx", 0), res.get("check_calc", 0)),
            "-" if res["s2_over_s1"] is None else "%.3f" % res["s2_over_s1"],
            res["peak_delay_bin"] if res.get("map_valid") else "-",
            "-" if peak is None else "%.0f" % peak["excess_bistatic_cm"],
            float(res["corr_power"]),
            res.get("baseline_valid"),
        )
    )


def one_arm(isac, period, neg, cfo):
    rate, mix = configure(isac, period, neg_mix=neg, cfo_bins=cfo)
    secs, done = acquire(isac)
    res = read_results(isac)
    print(
        "mix %s cfo %+.2f  RATE=0x%08x MIX=0x%08x"
        % ("neg" if neg else "pos", float(cfo), rate, mix)
    )
    print(report("arm", res, secs, done), flush=True)
    rk = rank_res(res) if done else (0, 0, -99, -9999, 0, 0)
    return rk, res, secs


print("ISAC LIVE — video + 1D sensing (cm). loading", BIT, os.path.getsize(BIT))
notes = isac_range.resolution_notes()
print(
    "Fs_ofdm=%.2f MS/s  bin_spacing bistatic=%.1f cm  mono_eq=%.1f cm  "
    "BW resolution mono≈%.1f cm (not 1 cm accuracy)"
    % (
        notes["fs_ofdm_hz"] / 1e6,
        notes["bin_spacing_bistatic_cm"],
        notes["bin_spacing_mono_cm"],
        notes["resolution_mono_cm"],
    )
)
ol = Overlay(BIT)
if not USE_PATH_A_CASPER:
    raise RuntimeError("Path A required for this live script")
set_path_a_casper_clocks()
rfdc = xrfdc.RFdc(ol.ip_dict["rfdc"])
setup_real_adc(rfdc, 2, 1, RFDC_REF_MHZ, RFDC_FS_MHZ)
setup_real_adc(rfdc, 2, 0, RFDC_REF_MHZ, RFDC_FS_MHZ)
isac = ol.pl_isac.mmio
ver = isac.read(REG["VERSION"])
print("receiver version %08x" % ver)
if ver != VERSION_EXPECT:
    raise RuntimeError(
        "wrong bit: version %08x expected %08x (need rx_isac_SOFT)"
        % (ver, VERSION_EXPECT)
    )

print("Pedestal should be about 358–896 MHz. Finding the -384 kHz carrier.")
# Try a few CFO offsets (in subcarrier bins) and keep the one that decodes best.
period = float(PERIOD)
best = None
for cfo in (-3.5, -4.0, -4.5, -5.0, -5.5):
    rk, res, secs = one_arm(isac, period, False, cfo)
    if best is None or rk > best[0]:
        best = (rk, cfo, res, secs)
    if locked(res) and ham16(res.get("check_rx", 0), res.get("check_calc", 1)) <= 2:
        best = (rk, cfo, res, secs)
        break
cfo_bins = best[1]
configure(isac, period, neg_mix=False, cfo_bins=cfo_bins)
print("Keeping mix pos cfo %+.2f." % cfo_bins, flush=True)


def with_cloud(isac, res, period, secs, cfo_bins):
    cloud, evm = None, None
    try:
        cloud, evm = quick_cloud(period, cfo_bins)
    except Exception as exc:
        print("constellation skipped:", type(exc).__name__, exc, flush=True)
    return render(isac, res, period, secs, cloud, evm)


try:
    secs0, done0 = acquire(isac, set_baseline=SET_BASELINE_ON_FIRST)
    res0 = read_results(isac)
    print(report("keep+baseline" if SET_BASELINE_ON_FIRST else "keep", res0, secs0, done0), flush=True)
    img = with_cloud(isac, res0, period, secs0, cfo_bins)
    display(img, display_id="p145b_isac_live")

    n = 0
    while True:
        secs, done = acquire(isac, set_baseline=False)
        res = read_results(isac)
        n += 1
        print(report("#%d" % n, res, secs, done), flush=True)
        img = with_cloud(isac, res, period, secs, cfo_bins)
        update_display(img, display_id="p145b_isac_live")
        time.sleep(LIVE_SLEEP_S)
except KeyboardInterrupt:
    isac.write(REG["CTRL"], 0)
    print("stopped")
