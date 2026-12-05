# ---- ISAC RD live receiver: video + range-Doppler map + QPSK ----
# Runs on the RX board (second RFSoC). Restart the kernel before pasting.
#
# Bitstream: p145b_wideband_iq_rx_isac_RD_FINE.bit if it is on the board
# (8x2048 map, ~17 cm columns, version 0x15AE0009). Otherwise RD_EQ
# (0x15AE0005) or RD (0x15AE0004), both with an 8x512 map (~70 cm columns).
# Copy the matching .hwh with the .bit. Each one is built by its own
# tcl/build_iq_rx_isac_rd*.tcl script.
# TX board runs rfsoc1_video_tx_onefclk.py (onefclk_plsys bitstream).
# Clocking (Path A): shared 10 MHz reference, CASPER LMK + LMX at 491.52 MHz.
#
# Left   = picture decoded in the FPGA (title shows if the checksum passed)
# Middle = QPSK constellation from a separate DMA capture, equalized in Python
#          with the training channel estimate smoothed over 16 carriers
# Right  = range-Doppler map from the FPGA. x = excess bistatic path (cm),
#          y = Doppler (Hz), row 4 is 0 Hz. The 8-symbol CPI makes the
#          Doppler axis coarse.
#
# Background subtraction: the first 30 maps are averaged as the empty scene
# and that average is subtracted from every later map. Keep the object out
# until the log prints "Background ready".
# If no RD bitstream is available, use rfsoc2_isac_live.py with SOFT.bit.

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
_BIT_FINE = "p145b_wideband_iq_rx_isac_RD_FINE.bit"
_BIT_EQ = "p145b_wideband_iq_rx_isac_RD_EQ.bit"
_BIT_RD = "p145b_wideband_iq_rx_isac_RD.bit"
# Use RD_FINE if present, then RD_EQ, then RD. VERSION_EXPECT must match the
# VERSION register of the loaded bitstream.
BIT_DIR = next((p for p in _CANDIDATES if os.path.isfile(p + "/" + _BIT_FINE)), None)
if BIT_DIR is not None:
    BIT_NAME = _BIT_FINE
    VERSION_EXPECT = 0x15AE0009
else:
    BIT_DIR = next((p for p in _CANDIDATES if os.path.isfile(p + "/" + _BIT_EQ)), None)
    if BIT_DIR is not None:
        BIT_NAME = _BIT_EQ
        VERSION_EXPECT = 0x15AE0005
    else:
        BIT_DIR = next((p for p in _CANDIDATES if os.path.isfile(p + "/" + _BIT_RD)), None)
        BIT_NAME = _BIT_RD
        VERSION_EXPECT = 0x15AE0004
if BIT_DIR is None:
    raise RuntimeError(
        _BIT_RD + " missing — build with tcl/build_iq_rx_isac_rd.tcl and copy "
        ".bit/.hwh to the board. Until then use rfsoc2_isac_live.py + SOFT.bit."
    )
BIT = BIT_DIR + "/" + BIT_NAME
FINE = VERSION_EXPECT == 0x15AE0009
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
DELAY_ZERO_BIN = 256
LAG_HI_FIT = 45000
# The Python constellation is slow, so it only runs on every 5th map.
QPSK_REFRESH_INTERVAL = 5
# x-axis window for the bench setup: antennas ~100 cm apart, object within
# ~50 cm of a frontend.
BENCH_CM_LO = -20.0
BENCH_CM_HI = 140.0
SET_BASELINE_ON_FIRST = True
# Map size and delay-bin stride depend on which bitstream was loaded.
N_ROW = 8
N_DELAY = 2048 if FINE else 512
RD_STRIDE = 1 if FINE else 4
RD_ZERO = 1024 if FINE else 256
BG_MAPS = 30
# Marker rule: a peak gets a red marker once it stays in the same column
# (+/-1) within one row of 0 Hz for CONFIRM_FRAMES maps in a row, and is at
# least CONFIRM_PEAK_RATIO times the median of the 0 Hz band. Up to two
# objects are marked if they are at least MIN_SEP_COLS columns apart.
CONFIRM_FRAMES = 5
CONFIRM_PEAK_RATIO = 8.0
MAX_TARGETS = 2
MIN_SEP_COLS = 8
_BG = {"acc": None, "n": 0, "mean": None, "fine_acc": None, "fine_mean": None}
_TRACK = {"hist": []}
_USE_BULK = False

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
    PEAK_DOPP=0x80, RD_INFO=0x84,
)
IMG_BASE = 0x2000
SOFT_BASE = 0x3000
DELAY_BASE = 0x4000
DIFF_BASE = 0x5000
RD_BASE = 0x8000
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
        "Path A CASPER: LMK+LMX491.52  ref=%.2f  Fs=%.2f"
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


def acquire(isac, set_baseline=False, timeout_s=12.0):
    """Arm one capture and wait for busy to clear. Returns (seconds, done)."""
    ctrl = CTRL_STRICT | CTRL_ARM | (CTRL_SET_BASELINE if set_baseline else 0)
    isac.write(REG["CTRL"], ctrl)
    t0 = time.perf_counter()
    while (not status(isac)["busy"]) and (time.perf_counter() - t0) < 0.05:
        time.sleep(0.0005)
    while status(isac)["busy"] and (time.perf_counter() - t0) < timeout_s:
        time.sleep(0.001)
    return time.perf_counter() - t0, not status(isac)["busy"]


def bulk_u32(isac, byte_offset, count):
    """Copy `count` AXI words from the MMIO window in one snapshot."""
    start = byte_offset // 4
    return np.array(isac.array[start:start + count], dtype=np.uint32, copy=True)


def slow_u32(isac, byte_offset, count):
    return np.array(
        [isac.read(byte_offset + 4 * i) for i in range(count)],
        dtype=np.uint32,
    )


def choose_readout(isac):
    """Use the array snapshot only when it matches a word-by-word read and is faster."""
    global _USE_BULK
    count = N_ROW * N_DELAY
    isac.write(REG["CTRL"], 0)
    try:
        t0 = time.perf_counter()
        slow = slow_u32(isac, RD_BASE, count)
        dt_slow = time.perf_counter() - t0
        t0 = time.perf_counter()
        fast = bulk_u32(isac, RD_BASE, count)
        dt_fast = time.perf_counter() - t0
    except Exception as exc:
        _USE_BULK = False
        print("bulk RD readout unavailable (%s). Using one read per word." % exc, flush=True)
        return
    match = bool(np.array_equal(slow, fast))
    _USE_BULK = match and dt_fast < dt_slow
    print(
        "RD readout benchmark: %d words, word reads %.0f ms, array snapshot %.0f ms, match=%s"
        % (count, 1000.0 * dt_slow, 1000.0 * dt_fast, match),
        flush=True,
    )
    if not match:
        print("array snapshot disagreed with word reads. Staying on word reads.", flush=True)
    elif not _USE_BULK:
        print("array snapshot was not faster. Staying on word reads.", flush=True)


def read_u32(isac, byte_offset, count):
    if _USE_BULK:
        return bulk_u32(isac, byte_offset, count)
    return slow_u32(isac, byte_offset, count)


def read_results(isac):
    r = {k: isac.read(v) for k, v in REG.items()}
    st = status(isac)
    soft = r["SOFT_INFO"]
    s1 = (r["S1_HI"] << 32) | r["S1_LO"]
    s2 = (r["S2_HI"] << 32) | r["S2_LO"]
    rd_info = r["RD_INFO"]
    return {
        "status": st,
        "corr_power": (r["MAG_HI"] << 32) | r["MAG_LO"],
        "frame_index": r["FRAME_ID"] & 0xFF,
        "magic": r["MAGIC"] & 0xFFFF,
        "hdr_count": (r["MAGIC"] >> 16) & 0xFF,
        "peak_delay_bin": r["PEAK_DELAY"],
        "peak_power": r["PEAK_PWR"],
        "peak_dopp": r["PEAK_DOPP"] & 0xFF,
        "rd_valid": bool(rd_info & 1),
        "rd_frame_count": (rd_info >> 16) & 0xFFFF,
        "check_rx": (r["CHECKSUM"] >> 16) & 0xFFFF,
        "check_calc": r["CHECKSUM"] & 0xFFFF,
        "checksum_ok": st["checksum_ok"],
        "magic_ok": st["magic_ok"],
        "image_valid": st["image_valid"],
        "soft_image_valid": bool(soft & 1),
        "s2_over_s1": (round(s2 / s1, 4) if s1 else None),
        "baseline_valid": st["baseline_valid"],
        "map_valid": st["map_valid"],
    }


def read_image(isac, base):
    # 64x36 picture, 2-bit pixels, one pixel in the low bits of each byte.
    words = read_u32(isac, base, 576)
    pix = np.stack([(words >> (8 * k)) & np.uint32(0x3) for k in range(4)], axis=1).reshape(-1)
    return pix.reshape(36, 64)


def read_delay(isac):
    return read_u32(isac, DELAY_BASE, 512).astype(np.float64)


def read_rd_map(isac):
    words = read_u32(isac, RD_BASE, N_ROW * N_DELAY)
    # Power is in the low 16 bits of each word.
    return (words & np.uint32(0xFFFF)).astype(np.float64).reshape(N_ROW, N_DELAY)


def note_background(rd, fine):
    """Average the first BG_MAPS raw maps. Call only while the scene is empty."""
    if _BG["mean"] is not None:
        return
    if _BG["acc"] is None:
        _BG["acc"] = np.zeros_like(rd, dtype=np.float64)
        _BG["fine_acc"] = np.zeros_like(fine, dtype=np.float64)
    _BG["acc"] += rd
    _BG["fine_acc"] += fine
    _BG["n"] += 1
    print("empty scene %d/%d — keep the object out" % (_BG["n"], BG_MAPS), flush=True)
    if _BG["n"] >= BG_MAPS:
        _BG["mean"] = _BG["acc"] / float(BG_MAPS)
        _BG["fine_mean"] = _BG["fine_acc"] / float(BG_MAPS)
        print("Background ready (%d maps). Place the object now." % BG_MAPS, flush=True)


def candidate_peaks(shown):
    """Up to MAX_TARGETS stationary peaks, separated along the extra-path axis."""
    if shown.size == 0 or float(np.max(shown)) <= 0.0:
        return []
    # Rows 3-5 are the Doppler bins around 0 Hz.
    band = shown[3:6]
    prof = band.max(axis=0)
    row_of = band.argmax(axis=0) + 3
    thresh = CONFIRM_PEAK_RATIO * (float(np.median(prof)) + 1e-9)
    chosen = []
    for c in np.argsort(prof)[::-1]:
        c = int(c)
        if float(prof[c]) < thresh:
            break
        if c > 0 and prof[c] < prof[c - 1]:
            continue
        if c + 1 < prof.size and prof[c] < prof[c + 1]:
            continue
        if any(abs(c - prev) < MIN_SEP_COLS for prev in chosen):
            continue
        row = int(row_of[c])
        if abs(row - 4) > 1:
            continue
        chosen.append(c)
        if len(chosen) == MAX_TARGETS:
            break
    return [(int(row_of[c]), c) for c in chosen]


def confirmed_targets(shown):
    """Return [(row, col), ...] after each column holds for CONFIRM_FRAMES."""
    peaks = candidate_peaks(shown)
    _TRACK["hist"].append(peaks)
    _TRACK["hist"] = _TRACK["hist"][-CONFIRM_FRAMES:]
    if len(_TRACK["hist"]) < CONFIRM_FRAMES:
        return []
    kept = []
    for row, col in peaks:
        if all(any(abs(col - c) <= 1 for _r, c in past) for past in _TRACK["hist"]):
            kept.append((row, col))
    kept.sort(key=lambda item: item[1])
    return kept


def ham16(word, ref=0xA55A):
    return bin((int(word) ^ int(ref)) & 0xFFFF).count("1")


def locked(res):
    return bool(res.get("magic_ok")) and int(res.get("frame_index", 99)) < 8


def bits_off(value, target, nbits):
    return bin((int(value) ^ int(target)) & ((1 << nbits) - 1)).count("1")


def header_errors(res):
    idx = int(res.get("frame_index", 255)) & 0xFF
    idx_off = min(bits_off(idx, k, 8) for k in range(8))
    return ham16(res.get("magic", 0)) + idx_off + bits_off(res.get("hdr_count", 255), 8, 8)


def rank_res(res):
    st = res.get("status") or {}
    if not st.get("cap_valid") or st.get("fit_err") or not st.get("front_valid"):
        return (0, 0, -99, -9999, 0, 0)
    delay = int(res.get("peak_delay_bin", 9999)) if st.get("map_valid") else 9999
    delay_score = -abs(delay - DELAY_ZERO_BIN)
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


def _cloud_on_wave(wave):
    """Equalize one grab. None when this buffer does not hold a full frame."""
    span = wave.size - video_link.FRAME + video_link.CP + video_link.NFFT
    if span < video_link.NFFT:
        return None
    score, body_lag, _mag = video_link._score_body(wave[:span])
    if score < 8.0:
        return None
    start0 = int(body_lag) - video_link.CP
    best = None
    for dt in range(-8, 9):
        rec = video_link.equalize_frame(wave, start0 + dt, smooth=16)
        if rec is None or rec.get("cloud_post") is None or rec.get("evm") is None:
            continue
        if best is None or rec["evm"] < best[0]:
            best = (rec["evm"], np.asarray(rec["cloud_post"]))
    return best


def quick_cloud(period, cfo_bins):
    head = video_link.FRAME + video_link.SPS
    for _attempt in range(4):
        ii, qq = grab()
        # First call only: search mixer sign, conjugate and CFO for the best
        # constellation, then reuse that setting on later calls.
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
                    rec = video_link.equalize_frame(cand, int(lag) - video_link.CP + dt, smooth=16)
                    if rec is not None and rec.get("evm") is not None and (
                        best_c[0] is None or rec["evm"] < best_c[0]
                    ):
                        best_c = (rec["evm"], float(c))
            _CLOUD_ORIENT.update(sign=best_o[1], conj=best_o[2], cfo=best_c[1])
            print(
                "constellation path: mix sign %+d conj %s cfo %+.2f EVM %s"
                % (
                    best_o[1],
                    best_o[2],
                    best_c[1],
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
        got = _cloud_on_wave(wave)
        if got is not None:
            return got[1], got[0]
    return None, None


def image_title(res):
    ck = ham16(res.get("check_rx", 0), res.get("check_calc", 0))
    if res.get("checksum_ok") or res.get("image_valid"):
        tag = "CHECKSUM VALID"
    elif res.get("soft_image_valid"):
        tag = "Video"
    else:
        tag = "waiting"
    return "%s\nham %d idx %d ck_ham %d" % (tag, ham16(res["magic"]), res["frame_index"], ck)


def take_map(isac, res):
    """Read the RD map and subtract the empty-scene background. Returns (shown, hits, mode)."""
    if not res.get("rd_valid"):
        return None, None, "no map"
    rd = read_rd_map(isac)
    if _BG["mean"] is None:
        note_background(rd, read_delay(isac))
        _TRACK["hist"] = []
        return rd, None, "empty scene %d/%d" % (_BG["n"], BG_MAPS)
    shown = np.maximum(rd - _BG["mean"], 0.0)
    return shown, confirmed_targets(shown), " "


class LivePanel:
    """Three-panel figure built once; each frame only updates the plotted data."""

    def __init__(self):
        self.fig, self.ax = plt.subplots(1, 3, figsize=(13.8, 4.3))
        self.im_vid = self.ax[0].imshow(
            np.zeros((36, 64), dtype=np.uint8),
            cmap="gray", vmin=0, vmax=3, interpolation="nearest",
        )
        self.ax[0].axis("off")
        self.scat = self.ax[1].scatter([], [], s=3, alpha=0.35, c="#1a5f9e", linewidths=0)
        for z in video_link.QPSK:
            self.ax[1].plot(np.real(z), np.imag(z), "rx", ms=8, mew=1.4)
        self.ax[1].set_xlim(-1.8, 1.8)
        self.ax[1].set_ylim(-1.8, 1.8)
        self.ax[1].set_aspect("equal")
        self.ax[1].grid(True, alpha=0.3)
        self.ax[1].set_xlabel("I")
        self.ax[1].set_ylabel("Q")
        self.ax[1].set_title("QPSK")
        self.axis_cm = isac_range.delay_axis_cm(n_bins=N_DELAY, zero_bin=RD_ZERO, stride=RD_STRIDE)
        self.fd_hz = isac_range.doppler_axis_hz()
        self.col_cm = isac_range.bin_spacing_cm(stride=RD_STRIDE)
        extent = [self.axis_cm[0], self.axis_cm[-1], self.fd_hz[0], self.fd_hz[-1]]
        self.im_rd = self.ax[2].imshow(
            np.zeros((N_ROW, N_DELAY)),
            origin="lower", aspect="auto", extent=extent,
            cmap="viridis", vmin=-30, vmax=0, interpolation="nearest",
        )
        self.ax[2].axvline(0.0, color="w", lw=0.6, ls=":")
        self.ax[2].set_xlim(BENCH_CM_LO, BENCH_CM_HI)
        self.mark, = self.ax[2].plot([], [], "o", mfc="none", mec="red", ms=16, mew=2.0)
        self.plus, = self.ax[2].plot([], [], "r+", ms=10, mew=1.5)
        self.ax[2].set_xlabel("extra path (cm), 1 column = %.0f cm" % self.col_cm)
        self.ax[2].set_ylabel("Doppler (Hz)")
        self.ax[2].set_title("range-Doppler")
        self.fig.colorbar(self.im_rd, ax=self.ax[2], fraction=0.046, pad=0.04, label="dB vs peak")
        self.fig.tight_layout(rect=(0, 0, 1, 0.92))
        self.buf = io.BytesIO()

    def png(self, res, period, secs, shown, hit, mode, image, cloud, evm, fps):
        if image is not None:
            self.im_vid.set_data(image)
        ck = ham16(res.get("check_rx", 0), res.get("check_calc", 0))
        tag = "Video OK" if res.get("checksum_ok") else "Video"
        self.ax[0].set_title("%s   ck_ham %d" % (tag, ck))
        if cloud is not None and np.size(cloud):
            self.scat.set_offsets(np.column_stack((np.real(cloud), np.imag(cloud))))
            lim = max(1.8, float(np.percentile(np.abs(cloud), 98)) * 1.15)
            self.ax[1].set_xlim(-lim, lim)
            self.ax[1].set_ylim(-lim, lim)
            self.ax[1].set_title("QPSK   EVM %s" % ("-" if evm is None else "%.2f" % evm))
        if shown is not None:
            rd_db = 10.0 * np.log10(np.maximum(shown, 1.0))
            rd_db -= np.max(rd_db)
            self.im_rd.set_data(rd_db)
            if not hit:
                self.mark.set_data([], [])
                self.plus.set_data([], [])
            else:
                cms, fds = [], []
                for hit_row, hit_col in hit:
                    cms.append(isac_range.excess_bistatic_cm(hit_col, zero_bin=RD_ZERO, stride=RD_STRIDE))
                    fds.append(isac_range.doppler_bin_hz(hit_row))
                self.mark.set_data(cms, fds)
                self.plus.set_data(cms, fds)
                mode = "object " + ", ".join("%.0f cm" % v for v in cms)
            self.ax[2].set_title("RD map   %s" % mode.strip())
        else:
            self.ax[2].set_title("range-Doppler")
        self.fig.suptitle(
            "%.1f fps   capture %.2f s   magic_ok %s" % (fps, secs, res["magic_ok"]),
            fontsize=11,
        )
        self.buf.seek(0)
        self.buf.truncate(0)
        self.fig.savefig(self.buf, format="png", dpi=100)
        return Image(data=self.buf.getvalue())


def report(tag, res, secs, done):
    return (
        "  %s  %.2fs%s  magic_ok=%s ck_ham=%d delay=%s dopp=%s excess_cm=%s corr=%.3g rd=%s"
        % (
            tag,
            secs,
            "" if done else " TIMEOUT",
            res["magic_ok"],
            ham16(res.get("check_rx", 0), res.get("check_calc", 0)),
            res["peak_delay_bin"] if res.get("map_valid") else "-",
            res.get("peak_dopp"),
            "%.0f" % isac_range.excess_bistatic_cm(res["peak_delay_bin"]) if res.get("map_valid") else "-",
            float(res["corr_power"]),
            res.get("rd_valid"),
        )
    )


def one_arm(isac, period, neg, cfo):
    rate, mix = configure(isac, period, neg_mix=neg, cfo_bins=cfo)
    secs, done = acquire(isac)
    res = read_results(isac)
    print("mix %s cfo %+.2f  RATE=0x%08x MIX=0x%08x" % ("neg" if neg else "pos", float(cfo), rate, mix))
    print(report("arm", res, secs, done), flush=True)
    rk = rank_res(res) if done else (0, 0, -99, -9999, 0, 0)
    return rk, res, secs


print("ISAC RD LIVE — loading", BIT, os.path.getsize(BIT))
print(isac_range.resolution_notes())
ol = Overlay(BIT)
set_path_a_casper_clocks()
rfdc = xrfdc.RFdc(ol.ip_dict["rfdc"])
setup_real_adc(rfdc, 2, 1, RFDC_REF_MHZ, RFDC_FS_MHZ)
setup_real_adc(rfdc, 2, 0, RFDC_REF_MHZ, RFDC_FS_MHZ)
isac = ol.pl_isac.mmio
ver = isac.read(REG["VERSION"])
print("receiver version %08x" % ver)
if ver != VERSION_EXPECT:
    raise RuntimeError("wrong bit: version %08x expected %08x (need rx_isac_RD)" % (ver, VERSION_EXPECT))
choose_readout(isac)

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


panel = LivePanel()
cloud, evm = None, None
fps_show = 0.0
acc = {k: 0.0 for k in ("fpga", "rd", "video", "qpsk", "plot", "total")}
qpsk_ran = 0

# Live loop: FPGA capture, RD map, picture, constellation (every 5th frame),
# redraw. Timing per stage is printed every 10 frames.
try:
    frame_i = 0
    while True:
        t_loop = time.perf_counter()
        secs, done = acquire(isac, set_baseline=(frame_i == 0 and SET_BASELINE_ON_FIRST))
        dt_fpga = time.perf_counter() - t_loop
        res = read_results(isac)
        t0 = time.perf_counter()
        shown, hit, mode = take_map(isac, res)
        dt_rd = time.perf_counter() - t0
        t0 = time.perf_counter()
        image = None
        if res["soft_image_valid"] or res.get("image_valid"):
            base = IMG_BASE if res.get("checksum_ok") else SOFT_BASE
            image = read_image(isac, base)
        dt_video = time.perf_counter() - t0
        t0 = time.perf_counter()
        if frame_i % QPSK_REFRESH_INTERVAL == 0:
            try:
                cloud, evm = quick_cloud(period, cfo_bins)
                qpsk_ran += 1
            except Exception as exc:
                print("constellation skipped:", type(exc).__name__, exc, flush=True)
        dt_qpsk = time.perf_counter() - t0
        t0 = time.perf_counter()
        img = panel.png(res, period, secs, shown, hit, mode, image, cloud, evm, fps_show)
        dt_plot = time.perf_counter() - t0
        if frame_i == 0:
            display(img, display_id="p145b_isac_rd")
        else:
            update_display(img, display_id="p145b_isac_rd")
        dt_total = time.perf_counter() - t_loop
        fps_show = 0.0 if dt_total <= 0 else 1.0 / dt_total
        acc["fpga"] += dt_fpga
        acc["rd"] += dt_rd
        acc["video"] += dt_video
        acc["qpsk"] += dt_qpsk
        acc["plot"] += dt_plot
        acc["total"] += dt_total
        tag = "keep" if frame_i == 0 else "#%d" % frame_i
        print(report(tag, res, secs, done) + "  fps %.1f" % (0.0 if dt_total <= 0 else 1.0 / dt_total), flush=True)
        frame_i += 1
        if frame_i % 10 == 0:
            scale = 1000.0 / 10.0
            print(
                "FPGA %.0f ms  RD %.0f ms  video %.0f ms  QPSK %.0f ms  plot %.0f ms  "
                "total %.0f ms  FPS %.2f  QPSK ran %d/10"
                % (
                    acc["fpga"] * scale, acc["rd"] * scale, acc["video"] * scale,
                    acc["qpsk"] * scale, acc["plot"] * scale, acc["total"] * scale,
                    10.0 / acc["total"] if acc["total"] else 0.0, qpsk_ran,
                ),
                flush=True,
            )
            acc = {k: 0.0 for k in acc}
            qpsk_ran = 0
except KeyboardInterrupt:
    isac.write(REG["CTRL"], 0)
    print("stopped")
