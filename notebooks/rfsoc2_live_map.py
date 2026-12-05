# Demo 1: live sensing map. Runs on the RX board (second RFSoC).
# TX board runs rfsoc1_sense_tx.py (leave it running).
# Bitstream: p145b_wideband_iq_rx_sense.bit. The FPGA builds each
# range-Doppler map; this cell finds the frame period and plots the map
# next to a QPSK constellation.
#
# Sync: autocorrelate one capture, try each strong lag with small offsets,
# and keep the period that gives the highest PL peak power.

import os
import sys
import numpy as np
from pynq import Overlay
import xrfdc
import xrfclk

# Same LMK04832 122.88 MHz and LMX2594 384 MHz registers the transmitter uses.
LMK_REGS = [0x000090,0x000010,0x000200,0x000306,0x0004D1,0x000563,0x000650,0x000C51,0x000D04,0x0100C0,0x01010A,0x010200,0x010340,0x010410,0x010512,0x010604,0x010750,0x010818,0x01090A,0x010A00,0x010B40,0x010C10,0x010D12,0x010E04,0x010F05,0x011008,0x01110A,0x011280,0x011340,0x011410,0x011512,0x011604,0x011700,0x011810,0x01190A,0x011A80,0x011B40,0x011C10,0x011D12,0x011E04,0x011F00,0x012018,0x01210A,0x012200,0x012340,0x012410,0x012512,0x012604,0x012755,0x012818,0x01290A,0x012A00,0x012B40,0x012C10,0x012D12,0x012E04,0x012F55,0x013000,0x01310A,0x013202,0x013340,0x013410,0x013512,0x013604,0x013705,0x013820,0x013900,0x013A0C,0x013B00,0x013C00,0x013D08,0x013E03,0x013F00,0x01400D,0x014100,0x014200,0x014311,0x014400,0x014500,0x01460E,0x01470E,0x014805,0x014945,0x014A05,0x014B06,0x014C00,0x014D00,0x014EC0,0x014F7F,0x015000,0x015102,0x015200,0x015300,0x015478,0x015500,0x015678,0x015700,0x015896,0x015904,0x015AB0,0x015BD4,0x015C20,0x015D00,0x015E1E,0x015F3B,0x016000,0x016102,0x01622D,0x016300,0x016400,0x01650C,0x016958,0x016A20,0x016B00,0x016C00,0x016D00,0x016E1B,0x017310,0x017700,0x018200,0x018300,0x016600,0x016700,0x01680C,0x055500]
LMX_REGS = [0x700000,0x6F0000,0x6E0000,0x6D0000,0x6C0000,0x6B0000,0x6A0000,0x690021,0x680000,0x670000,0x663F80,0x650011,0x640000,0x630000,0x620200,0x610888,0x600000,0x5F0000,0x5E0000,0x5D0000,0x5C0000,0x5B0000,0x5A0000,0x590000,0x580000,0x570000,0x560000,0x55D300,0x540001,0x530000,0x521E00,0x510000,0x506666,0x4F0026,0x4E0003,0x4D0000,0x4C000C,0x4B0980,0x4A0000,0x49003F,0x480001,0x470081,0x46C350,0x450000,0x4403E8,0x430000,0x4201F4,0x410000,0x401388,0x3F0000,0x3E0322,0x3D00A8,0x3C0000,0x3B0001,0x3A8001,0x390020,0x380000,0x370000,0x360000,0x350000,0x340820,0x330080,0x320000,0x314180,0x300300,0x2F0300,0x2E07FC,0x2DC0CC,0x2C0C23,0x2B0000,0x2A0000,0x290000,0x280000,0x270001,0x260000,0x250304,0x24004B,0x230004,0x220000,0x211E21,0x200393,0x1F43EC,0x1E318C,0x1D318C,0x1C0488,0x1B0002,0x1A0DB0,0x190624,0x18071A,0x17007C,0x160001,0x150401,0x14E048,0x1327B7,0x120064,0x11012C,0x100080,0x0F064F,0x0E1E70,0x0D4000,0x0C5001,0x0B0018,0x0A10D8,0x090604,0x082000,0x0740B2,0x06C802,0x0500C8,0x040A43,0x030642,0x020500,0x010808,0x00249C]


def set_384_clocks():
    if xrfclk.lmk_devices == [] or xrfclk.lmx_devices == []:
        xrfclk.xrfclk._find_devices()
    if xrfclk.lmk_devices == [] or xrfclk.lmx_devices == []:
        raise RuntimeError("xrfclk found no LMK/LMX chips")
    for lmk in xrfclk.lmk_devices:
        xrfclk.xrfclk._write_LMK_regs(LMK_REGS, lmk)
    for lmx in xrfclk.lmx_devices:
        xrfclk.xrfclk._write_LMX_regs(LMX_REGS, lmx)
    print("384 MHz clocks written", len(xrfclk.lmk_devices), "LMK", len(xrfclk.lmx_devices), "LMX")

_CANDIDATES = [
    "/home/xilinx/jupyter_notebooks/jupyter_notebooks/ISAC_OFDM_Reciever_p145b",
    "/home/xilinx/jupyter_notebooks/p145b_wideband",
    "/home/xilinx/jupyter_notebooks/jupyter_notebooks/p145b_wideband",
]
BIT_DIR = next((p for p in _CANDIDATES if os.path.isfile(p + "/p145b_wideband_iq_rx_sense.bit")), _CANDIDATES[0])
BIT = BIT_DIR + "/p145b_wideband_iq_rx_sense.bit"
for _folder in _CANDIDATES + [BIT_DIR, os.getcwd()]:
    if _folder and _folder not in sys.path:
        sys.path.insert(0, _folder)


def setup_real_adc(rfdc, tile_index, block_index, pll_mhz):
    tile = rfdc.adc_tiles[tile_index]
    block = tile.blocks[block_index]
    # PLL rate is passed in: 3237 MHz lines the RX frame up with the TX frame
    # on this board, the nominal 3840 MHz does not.
    if block_index == 0:
        tile.DynamicPLLConfig(1, 384.0, float(pll_mhz))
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


print("loading", BIT, os.path.getsize(BIT))
ol = Overlay(BIT)
set_384_clocks()
rfdc = xrfdc.RFdc(ol.ip_dict["rfdc"])
PLL_MHZ = 3237.0
setup_real_adc(rfdc, 2, 1, PLL_MHZ)
setup_real_adc(rfdc, 2, 0, PLL_MHZ)

sense = ol.pl_sense.mmio
import time
from pynq import allocate

TX_MIX = 1565943398
FRAME = 20480


def grab():
    ib = allocate(shape=(32768,), dtype=np.int16)
    qb = allocate(shape=(32768,), dtype=np.int16)
    ol.capture_gpio.mmio.write(0x0, 0)
    time.sleep(0.05)
    ol.dma_i.recvchannel.transfer(ib)
    ol.dma_q.recvchannel.transfer(qb)
    ol.capture_gpio.mmio.write(0x0, 1)
    t0 = time.time()
    while time.time() - t0 < 2.0:
        if (not ol.dma_i.recvchannel.running) and (not ol.dma_q.recvchannel.running):
            break
        time.sleep(0.05)
    ol.capture_gpio.mmio.write(0x0, 0)
    ii = np.array(ib, copy=True)
    qq = np.array(qb, copy=True)
    ib.freebuffer()
    qb.freebuffer()
    return ii, qq


def frame_lag(ii, qq):
    z = ii.astype(np.float64) + 1j * qq.astype(np.float64)
    z = z - z.mean()
    n = int(z.size)
    ac = np.abs(np.fft.ifft(np.fft.fft(z) * np.conj(np.fft.fft(z))))
    med = float(np.median(ac[3000:8000])) + 1e-9
    wide = 8000 + int(np.argmax(ac[8000:32000]))
    # Sensing TX usually peaks near 17015. Only use that band when it is
    # strong; otherwise take the strongest lag in the legal range.
    band0 = 16940
    band = band0 + int(np.argmax(ac[band0:17181]))
    band_r = float(ac[band] / med)
    wide_r = float(ac[wide] / med)
    strong = []
    for lag in (band, wide, n - wide, 17007, 17009, 16296, 14934):
        lag = int(lag)
        if 12000 <= lag <= 20479 and float(ac[lag] / med) >= 8.0:
            if lag not in strong:
                strong.append(lag)
    if band_r >= 8.0:
        period = int(band)
    elif strong:
        period = max(strong, key=lambda lag: (float(ac[lag]), lag))
    else:
        period = int(band)
    return (
        int(period),
        float(ac[int(np.clip(period, 0, n - 1))] / med),
        int(wide),
        wide_r,
        band_r,
        strong,
    )


period, ratio, raw_lag, raw_ratio, band_r, strong = frame_lag(*grab())
print(
    "PLL", PLL_MHZ, "frame", period, "ratio", round(ratio, 1),
    "raw lag", raw_lag, "ratio", round(raw_ratio, 1),
    "band ratio", round(band_r, 1),
    "strong", strong,
)

# The live map runs even without a good lock; lock quality is only printed.
FALLBACK_PERIOD = 13804  # period from a good measured lock, used only if the search finds nothing


def run_once(try_period):
    # 0x1C = resampler rate word, 0x20 = mixer word. Pulse start (0x00) and
    # wait for the map count in status bits 31:8 to change.
    sense.write(0x00, 0)
    time.sleep(0.05)
    sense.write(0x1C, int(round(try_period / FRAME * (1 << 32))) & 0xFFFFFFFF)
    sense.write(0x20, int(round(TX_MIX * FRAME / try_period)) & 0xFFFFFFFF)
    before_gen = sense.read(0x04) >> 8
    sense.write(0x00, 1)
    time.sleep(0.05)
    sense.write(0x00, 0)
    status_word = 0
    for _ in range(20):
        time.sleep(0.25)
        status_word = sense.read(0x04)
        if (status_word >> 8) != before_gen:
            break
    peak_power = sense.read(0x18)
    print(
        "period", try_period, "power", peak_power,
        "delay", sense.read(0x10), "doppler", sense.read(0x14),
        "lag", sense.read(0x08),
    )
    return peak_power, status_word, (status_word >> 8) != before_gen


# Try every strong lag with small offsets and keep the highest-power lock.
bases = [period] + [lag for lag in strong if lag != period]
tries = []
for base in bases:
    for off in (0, 8, -8, 16, -16, 2, -2):
        try_period = base + off
        if 12000 <= try_period <= 20479 and try_period not in tries:
            tries.append(try_period)
# Also try offsets around the raw autocorrelation peak.
for off in (0, 8, -8, 16, -16, 2, -2):
    try_period = int(raw_lag) + off
    if 12000 <= try_period <= 20479 and try_period not in tries:
        tries.append(try_period)
if not tries:
    tries = [FALLBACK_PERIOD]
print("trying", tries)

best_peak, best_status, best_period, best_ok = -1, 0, tries[0], False
for try_period in tries:
    peak, status, changed = run_once(try_period)
    # Prefer a try that produced a new map; among equals keep the strongest peak.
    better = False
    if changed and not best_ok:
        better = True
    elif changed == best_ok and peak > best_peak:
        better = True
    if better:
        best_peak, best_status, best_period, best_ok = peak, status, try_period, changed

period, peak, status = best_period, max(best_peak, 0), best_status
if peak >= 2000 and best_ok:
    print("locked period", period, "power", peak)
else:
    print(
        "weak/no lock — still running live map. period", period,
        "power", peak, "(start rfsoc1_sense_tx.py if TX is off)",
    )

import io
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from IPython.display import Image, display, update_display
N_ROW = 8
N_DELAY = 512
shown = {"ready": False}


def read_power(status_word):
    # Status bit 2 selects which map bank (0x1000 or 0x5000) holds the latest map.
    base = 0x5000 if (status_word & 0x4) else 0x1000
    n = N_ROW * N_DELAY
    try:
        block = np.array(sense.array[base // 4:base // 4 + n], copy=True)
    except Exception:
        try:
            block = np.array(sense.mmio.array[base // 4:base // 4 + n], copy=True)
        except Exception:
            block = np.empty(n, dtype=np.uint32)
            for i in range(n):
                block[i] = sense.read(base + 4 * i)
    return (block & 0xFFFF).reshape(N_ROW, N_DELAY).astype(np.float64)


_cloud_err = {"shown": False}


def _one_symbol(wave, start):
    """Equalize symbol 1 using only bins with channel gain above the median."""
    import video_link
    if start < 0 or start + 2 * video_link.SPS > wave.size:
        return None
    y0 = np.fft.fft(video_link._body(wave, start, 0))
    x0 = video_link.TRAIN[video_link.BINS]
    h = y0[video_link.BINS] * np.conj(x0)
    mag = np.abs(h)
    keep = video_link.DATA & (mag >= np.median(mag))
    if int(np.count_nonzero(keep)) < 32:
        return None
    y1 = np.fft.fft(video_link._body(wave, start, 1))[video_link.BINS]
    hk = h[keep]
    eq = y1[keep] * np.conj(hk) / (np.abs(hk) ** 2 + 1e-18)
    ph = np.angle(np.mean((eq / (np.abs(eq) + 1e-18)) ** 4)) / 4.0
    return eq * np.exp(-1j * ph)


def sense_cloud(period_now):
    """Equalize one sensing symbol against the training symbol. Returns (None, None) on failure."""
    try:
        import video_link
        ii, qq = grab()
        mixed = video_link._sense_mix(ii, qq, period_now, sign=+1.0)
        wave = video_link._sense_stretch(mixed, float(period_now), method="linear")
        _score, body_lag, _mag = video_link._score_body(wave[: min(wave.size, 28672)])
        start0 = int(body_lag) - video_link.CP
        best = None
        for dt in (0, -1, 1, -2, 2, -4, 4, -8, 8, -16, 16):
            eq = _one_symbol(wave, start0 + dt)
            if eq is None:
                continue
            evm = video_link._evm(eq)
            if best is None or evm < best[0]:
                best = (evm, eq)
        if best is None:
            return None, None
        data = best[1]
        if data.size > 2500:
            data = data[:: int(np.ceil(data.size / 2500.0))]
        return data, best[0]
    except Exception as exc:
        if not _cloud_err["shown"]:
            print("constellation skipped:", exc)
            _cloud_err["shown"] = True
        return None, None


def show_map(power, peak_pwr, period_now, locked, cloud=None, evm=None):
    db = 10.0 * np.log10(power / (power.max() + 1e-12) + 1e-12)
    delay_ns = (np.arange(N_DELAY) - 256) * 4 / 1.92e9 * 1e9
    doppler_khz = (np.arange(N_ROW) - 4) * 93.75
    fig, ax = plt.subplots(
        1, 2, figsize=(11.2, 4.4), gridspec_kw={"width_ratios": [1.35, 1.0]}
    )
    image = ax[0].imshow(
        db, origin="lower", aspect="auto", interpolation="nearest",
        extent=[delay_ns[0], delay_ns[-1], doppler_khz[0], doppler_khz[-1]],
        vmin=-30, vmax=0, cmap="viridis",
    )
    ax[0].set_xlabel("Delay from window start (ns)")
    ax[0].set_ylabel("Doppler (kHz)")
    ax[0].set_title(
        "Live range-Doppler  period %d  power %d%s"
        % (period_now, int(peak_pwr), "" if locked else "  (weak)")
    )
    fig.colorbar(image, ax=ax[0], fraction=0.046, pad=0.04, label="Power (dB below peak)")
    if cloud is not None and np.size(cloud):
        import video_link
        ax[1].scatter(np.real(cloud), np.imag(cloud), s=4, alpha=0.35, c="#1a5f9e", linewidths=0)
        for z in video_link.QPSK:
            ax[1].plot(np.real(z), np.imag(z), "rx", ms=8, mew=1.4)
        lim = max(1.8, float(np.percentile(np.abs(cloud), 98)) * 1.15)
        ax[1].set_xlim(-lim, lim)
        ax[1].set_ylim(-lim, lim)
        ax[1].set_aspect("equal")
        ax[1].axhline(0, color="k", lw=0.4)
        ax[1].axvline(0, color="k", lw=0.4)
        ax[1].grid(True, alpha=0.3)
        ax[1].set_title("QPSK  EVM %s" % ("-" if evm is None else "%.3f" % evm))
    else:
        ax[1].text(0.5, 0.5, "constellation on the next grab", ha="center", va="center")
        ax[1].set_title("QPSK")
    ax[1].set_xlabel("I")
    ax[1].set_ylabel("Q")
    fig.tight_layout()
    buf = io.BytesIO()
    fig.savefig(buf, format="png", dpi=100)
    plt.close(fig)
    img = Image(data=buf.getvalue())
    if not shown["ready"]:
        display(img, display_id="p145b_rd")
        shown["ready"] = True
    else:
        update_display(img, display_id="p145b_rd")


# Program the chosen period once, then always stream maps.
sense.write(0x00, 0)
time.sleep(0.05)
sense.write(0x1C, int(round(period / FRAME * (1 << 32))) & 0xFFFFFFFF)
sense.write(0x20, int(round(TX_MIX * FRAME / period)) & 0xFFFFFFFF)
show_map(read_power(status), peak, period, peak >= 2000 and best_ok, *sense_cloud(period))
print("Live map running. Kernel -> Interrupt stops it.")
try:
    while True:
        sense.write(0x00, 0)
        time.sleep(0.02)
        before = sense.read(0x04) >> 8
        sense.write(0x00, 1)
        time.sleep(0.02)
        sense.write(0x00, 0)
        status = 0
        t0 = time.time()
        while time.time() - t0 < 8.0:
            status = sense.read(0x04)
            if (status >> 8) != before:
                break
            time.sleep(0.02)
        peak = sense.read(0x18)
        # Redraw every time, even if the power is weak or no new map arrived.
        show_map(read_power(status), peak, period, peak >= 2000, *sense_cloud(period))
except KeyboardInterrupt:
    sense.write(0x00, 0)
    print("stopped")
