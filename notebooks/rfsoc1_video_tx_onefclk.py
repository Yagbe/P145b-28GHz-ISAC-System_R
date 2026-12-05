# Demo 2: video transmitter, 64x36 pictures over the OFDM link.
# Runs on the TX (first RFSoC). Pair with rfsoc2_video_rx_pl_soft.py on the RX.
#
# Needs in the same folder:
#   p145b_wideband_iq_pl_mod_video_onefclk_plsys.bit (+ .hwh)
#   video_link.py
# I and Q leave the PL on one clock (clk_dac2) into DAC tiles 2 and 0.
# Any leftover I/Q offset can be measured on the RX with
# rfsoc2_video_error_map_cell.py.
# Stop the sensing TX kernel first so only this bitstream is loaded.
#
# Clocking (Path A, CASPER): a shared 10 MHz goes into CLK IN on both boards.
#   CASPER LMK (245.76 MHz LMX ref) + LMX2594 at 491.52 MHz, RFDC ref 491.52 / Fs 3440.64.
#   The CASPER LMK settings only work with the matching 491.52 LMX settings,
#   not the 384 MHz ones.

import os
import sys
import time
import io
import numpy as np
from IPython.display import Image, display, update_display
from pynq import Overlay
import xrfdc
import xrfclk
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

_CANDIDATES = [
    "/home/xilinx/jupyter_notebooks/p145b_wideband",
    "/home/xilinx/jupyter_notebooks/jupyter_notebooks/p145b_wideband",
]
BIT_NAME = "p145b_wideband_iq_pl_mod_video_onefclk_plsys.bit"
BIT_DIR = next((p for p in _CANDIDATES if os.path.isfile(p + "/" + BIT_NAME)), None)
if BIT_DIR is None:
    raise RuntimeError("copy " + BIT_NAME + " and the matching .hwh into p145b_wideband")
BIT = BIT_DIR + "/" + BIT_NAME

for folder in _CANDIDATES + [os.getcwd(), BIT_DIR]:
    if folder not in sys.path:
        sys.path.insert(0, folder)
try:
    import video_link
except ImportError as exc:
    raise RuntimeError("copy video_link.py into p145b_wideband next to this cell") from exc

USE_PATH_A_CASPER = True
RFDC_REF_MHZ = 491.52
RFDC_FS_MHZ = 3440.64  # 7 * 491.52, same as RX
FS_OFDM = RFDC_FS_MHZ * 1e6 / 2.0
# Must match REPEATS in pl_ofdm_mod_video.v.
PICTURE_REPEATS = 8192
PICTURE_DWELL_S = PICTURE_REPEATS * 20480 / FS_OFDM

# CASPER LMK04828 settings: CLKin0 = 10 MHz, PL clock 122.88 MHz, LMX ref 245.76 MHz.
CASPER_LMK_REGS = [0x000090,0x000010,0x000200,0x000306,0x0004D0,0x00055B,0x000600,0x000C51,0x000D04,0x01006A,0x010155,0x010255,0x010301,0x010422,0x010500,0x010673,0x010703,0x01086A,0x010955,0x010A55,0x010B00,0x010C22,0x010D00,0x010EF0,0x010F30,0x01106A,0x011155,0x011255,0x011301,0x011422,0x011500,0x011673,0x011703,0x01186A,0x011955,0x011A55,0x011B01,0x011C22,0x011D00,0x011E72,0x011F03,0x012074,0x012155,0x012255,0x012301,0x012422,0x012500,0x012670,0x012733,0x01286A,0x012955,0x012A55,0x012B00,0x012C22,0x012D00,0x012EF0,0x012F30,0x01306A,0x013155,0x013255,0x013301,0x013422,0x013500,0x013673,0x013703,0x013800,0x013903,0x013A01,0x013B40,0x013C00,0x013D01,0x013E03,0x013F02,0x014001,0x014100,0x014200,0x014331,0x0144FF,0x01457F,0x01461B,0x01470A,0x014802,0x014942,0x014A06,0x014B26,0x014C00,0x014D00,0x014EC0,0x014F7F,0x015011,0x015102,0x015200,0x015300,0x01540C,0x015500,0x01567D,0x015703,0x0158C0,0x015900,0x015AC0,0x015BDA,0x015C20,0x015D00,0x015E00,0x015F0B,0x016000,0x016119,0x016244,0x016300,0x016400,0x0165A0,0x0171AA,0x017202,0x017C15,0x017D33,0x016600,0x016700,0x0168C0,0x016959,0x016A20,0x016B00,0x016C00,0x016D00,0x016E13,0x017300,0x018200,0x018300,0x018400,0x018500,0x018800,0x018900,0x018A00,0x018B00,0x1FFD00,0x1FFE00,0x1FFF53]

# RFSoC-PYNQ LMX2594_491.52 settings (OSC_IN = 245.76 MHz from the LMK).
LMX_491_REGS = [0x700000,0x6F0000,0x6E0000,0x6D0000,0x6C0000,0x6B0000,0x6A0000,0x690021,0x680000,0x670000,0x663F80,0x650011,0x640000,0x630000,0x620200,0x610888,0x600000,0x5F0000,0x5E0000,0x5D0000,0x5C0000,0x5B0000,0x5A0000,0x590000,0x580000,0x570000,0x560000,0x55D300,0x540001,0x530000,0x521E00,0x510000,0x506666,0x4F0026,0x4E00E5,0x4D0000,0x4C000C,0x4B0940,0x4A0000,0x49003F,0x480001,0x470081,0x46C350,0x450000,0x4403E8,0x430000,0x4201F4,0x410000,0x401388,0x3F0000,0x3E0322,0x3D00A8,0x3C0000,0x3B0001,0x3A8001,0x390020,0x380000,0x370000,0x360000,0x350000,0x340820,0x330080,0x320000,0x314180,0x300300,0x2F0300,0x2E07FC,0x2DC0DF,0x2C1F20,0x2B0000,0x2A0000,0x290000,0x280000,0x270001,0x260000,0x250104,0x240140,0x230004,0x220000,0x211E21,0x200393,0x1F43EC,0x1E318C,0x1D318C,0x1C0488,0x1B0002,0x1A0DB0,0x190624,0x18071A,0x17007C,0x160001,0x150401,0x14C848,0x1327B7,0x120064,0x110117,0x100080,0x0F064F,0x0E1E40,0x0D4000,0x0C5001,0x0B00A8,0x0A10D8,0x090604,0x082000,0x0740B2,0x06C802,0x0500C8,0x040C43,0x030642,0x020500,0x010809,0x00241C]


def set_path_a_casper_clocks():
    """Write the CASPER LMK (10 MHz CLKin0) and LMX 491.52 settings. Same on both boards."""
    if xrfclk.lmk_devices == [] or xrfclk.lmx_devices == []:
        xrfclk.xrfclk._find_devices()
    for lmk in xrfclk.lmk_devices:
        xrfclk.xrfclk._write_LMK_regs(CASPER_LMK_REGS, lmk)
    for lmx in xrfclk.lmx_devices:
        xrfclk.xrfclk._write_LMX_regs(LMX_491_REGS, lmx)
    # Reg 0x140 = 0x01 in the list above clears SYSREF_GBL_PD (pulser off,
    # generator powered), so SDCLKout11, the FPGA SYSREF (7.68 MHz on the
    # 4x2), toggles. Pulse SYSREF_CLR (0x143 bit 7) so the delay buffer starts clean.
    for lmk in xrfclk.lmk_devices:
        xrfclk.xrfclk._write_LMK_regs([0x0143B1], lmk)
    time.sleep(0.001)
    for lmk in xrfclk.lmk_devices:
        xrfclk.xrfclk._write_LMK_regs([0x014331], lmk)
    print(
        "Path A CASPER: LMK+LMX491.52  SYSREF on (SDCLKout11)  ref=%.2f  Fs=%.2f"
        % (RFDC_REF_MHZ, RFDC_FS_MHZ),
        len(xrfclk.lmk_devices), "LMK",
        len(xrfclk.lmx_devices), "LMX",
    )


def setup_dac(tile):
    """Set up one DAC tile: PLL at the Path A ref/Fs, NCO 0 Hz, C2R mixer."""
    block = tile.blocks[0]
    try:
        tile.DynamicPLLConfig(1, float(RFDC_REF_MHZ), float(RFDC_FS_MHZ))
    except Exception as exc:
        print("PLL skip:", exc)
    block.NyquistZone = 1
    if hasattr(block, "IMRPassMode"):
        block.IMRPassMode = 0
    if hasattr(block, "InvSincFIR"):
        block.InvSincFIR = 0
    try:
        if hasattr(block, "SetDACVOP"):
            block.SetDACVOP(32000)
            print("DAC VOP set to 32000 uA")
    except Exception as exc:
        print("DAC VOP skip:", exc)
    block.MixerSettings = {
        "CoarseMixFreq": xrfdc.COARSE_MIX_BYPASS,
        "EventSource": xrfdc.EVNT_SRC_IMMEDIATE,
        "FineMixerScale": xrfdc.MIXER_SCALE_1P0,
        "Freq": 0.0,
        "MixerMode": xrfdc.MIXER_MODE_C2R,
        "MixerType": xrfdc.MIXER_TYPE_FINE,
        "PhaseOffset": 0.0,
    }
    block.UpdateEvent(xrfdc.EVENT_MIXER)


def show_tx_pictures(active_index):
    frames = [video_link.render_frame(i) for i in range(video_link.N_FRAMES)]
    fig = plt.figure(figsize=(10.5, 3.6))
    grid = fig.add_gridspec(2, 1, height_ratios=[2.2, 1.2], hspace=0.35)
    ax_now = fig.add_subplot(grid[0, 0])
    ax_strip = fig.add_subplot(grid[1, 0])
    ax_now.imshow(frames[active_index], cmap="gray", vmin=0, vmax=3, interpolation="nearest")
    ax_now.set_title("Now sending picture %s of 8" % active_index)
    ax_now.set_xticks([])
    ax_now.set_yticks([])
    strip = np.concatenate(frames, axis=1)
    ax_strip.imshow(strip, cmap="gray", vmin=0, vmax=3, interpolation="nearest", aspect="auto")
    ax_strip.set_title("Full loop (0 .. 7). Bright block steps right each picture.")
    ax_strip.set_xticks([])
    ax_strip.set_yticks([])
    w = video_link.WIDTH
    ax_strip.axvline(active_index * w, color="red", linewidth=1.5)
    ax_strip.axvline((active_index + 1) * w - 1, color="red", linewidth=1.5)
    fig.suptitle("Video transmitter preview (Path A CASPER)", fontsize=12)
    fig.subplots_adjust(left=0.04, right=0.98, top=0.88, bottom=0.08)
    buf = io.BytesIO()
    fig.savefig(buf, format="png", dpi=110)
    plt.close(fig)
    return Image(data=buf.getvalue())


print("loading", BIT, os.path.getsize(BIT))
ol = Overlay(BIT)
rfdc = xrfdc.RFdc(ol.ip_dict["rfdc"])

if USE_PATH_A_CASPER:
    set_path_a_casper_clocks()
else:
    raise RuntimeError("Path A CASPER required for this cell")

setup_dac(rfdc.dac_tiles[2])  # DAC_A = I
setup_dac(rfdc.dac_tiles[0])  # DAC_B = Q
# Both tile FIFOs restart together, after both PLLs are up.
for _t in (2, 0):
    rfdc.dac_tiles[_t].SetupFIFO(False)
for _t in (2, 0):
    rfdc.dac_tiles[_t].SetupFIFO(True)

def align_dac_tiles(rfdc_obj):
    """Multi-tile sync DAC tiles 0 and 2 to SYSREF so the I/Q skew is the same every start."""
    if not hasattr(rfdc_obj, "mts_dac"):
        print("DAC tile sync skipped: this xrfdc has no mts_dac", flush=True)
        return
    cfg = rfdc_obj.mts_dac_config
    cfg.Tiles = (1 << 2) | (1 << 0)
    cfg.RefTile = 2
    cfg.Target_Latency = -1
    try:
        cfg.SysRef_Enable = 1
    except Exception:
        pass
    try:
        report = rfdc_obj.mts_dac()
    except Exception as exc:
        print("DAC tile sync failed:", exc, flush=True)
        print("TX is still on. I/Q offset may still change on the next start.", flush=True)
        return
    print(
        "DAC tile sync ok. latency I(tile2)=%s Q(tile0)=%s  offset I=%s Q=%s"
        % (report.Latency[2], report.Latency[0], report.Offset[2], report.Offset[0]),
        flush=True,
    )

align_dac_tiles(rfdc)
print("waiting 12 s for the eight video frames to finish building in the FPGA...")
time.sleep(12.0)
print("NCO 0 C2R. Path A CASPER video TX on (ref %.2f / Fs %.2f)." % (RFDC_REF_MHZ, RFDC_FS_MHZ))
print("Check Spectrum Analyzer A: pedestal about 358–896 MHz (Path A), not flat ~-80 dBFS.")
print("If flat ~-80 dBFS, RF is not up — do not start the RX yet.")
print("One picture ~%.0f ms, then next. Eight pictures loop. DAC stays on if preview stops." % (PICTURE_DWELL_S * 1000.0))
print("RX LIVE PL: rfsoc2_video_rx_pl_soft.py + SOFT.bit (same Path A CASPER).")
print("Kernel -> Interrupt stops preview only; RF stays on.")

_DAC_VOP_MUTE_CANDIDATES_UA = (2250, 4050, 6400, 10000)


def mute_tx_rf(rfdc_obj):
    """Turn the DAC outputs down without reloading the bitstream (check on the spectrum analyzer)."""
    for tile_index in (2, 0):
        tile = rfdc_obj.dac_tiles[tile_index]
        block = tile.blocks[0]
        try:
            tile.SetupFIFO(False)
            print("DAC tile %d SetupFIFO(False)" % tile_index, flush=True)
        except Exception as exc:
            print("DAC tile %d SetupFIFO(False) failed:" % tile_index, exc, flush=True)
        if hasattr(block, "SetDACVOP"):
            ok = False
            for vop in _DAC_VOP_MUTE_CANDIDATES_UA:
                try:
                    block.SetDACVOP(int(vop))
                    print("DAC tile %d VOP -> %d uA (mute floor)" % (tile_index, int(vop)), flush=True)
                    ok = True
                    break
                except Exception as exc:
                    print("DAC tile %d SetDACVOP(%d) failed: %s" % (tile_index, int(vop), exc), flush=True)
            if not ok:
                print("DAC tile %d: no legal VOP mute value worked" % tile_index, flush=True)
    print("mute_tx_rf returned — LOOK AT Spectrum Analyzer A.", flush=True)


def unmute_tx_rf(rfdc_obj, vop_ua=32000):
    """Restore the DAC FIFOs and VOP after mute_tx_rf."""
    for tile_index in (2, 0):
        tile = rfdc_obj.dac_tiles[tile_index]
        block = tile.blocks[0]
        try:
            if hasattr(block, "SetDACVOP"):
                block.SetDACVOP(int(vop_ua))
                print("DAC tile %d VOP -> %d uA" % (tile_index, int(vop_ua)))
        except Exception as exc:
            print("DAC tile %d SetDACVOP failed:" % tile_index, exc)
        try:
            tile.SetupFIFO(True)
            print("DAC tile %d SetupFIFO(True)" % tile_index)
        except Exception as exc:
            print("DAC tile %d SetupFIFO(True) failed:" % tile_index, exc)
    print("unmute_tx_rf returned — VERIFY Spectrum Analyzer A pedestal is back.")


shown = {"ready": False}
t0 = time.time()
try:
    while True:
        idx = int(((time.time() - t0) / PICTURE_DWELL_S)) % video_link.N_FRAMES
        img = show_tx_pictures(idx)
        if not shown["ready"]:
            display(img, display_id="p145b_tx_video")
            shown["ready"] = True
        else:
            update_display(img, display_id="p145b_tx_video")
        time.sleep(PICTURE_DWELL_S)
except KeyboardInterrupt:
    print("transmitter PREVIEW stopped — RF / DAC are STILL ON.", flush=True)
    print("Do NOT treat interrupt or Kernel Restart as TX-off proof.", flush=True)
