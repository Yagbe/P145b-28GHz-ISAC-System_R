# Demo 1: sensing transmitter (no pictures). Runs on the TX (first RFSoC).
# Loads p145b_wideband_iq_pl_mod.bit and leaves the DACs running; then run
# rfsoc2_live_map.py on the RX.
# EVK setup: TX board on Tx, RX board on Rx, ~28 GHz, beam 0, antennas facing.
# For the video link (Demo 2) use rfsoc1_video_tx_onefclk.py instead.

import os
import time
from pynq import Overlay
import xrfdc
from rfsoc_ofdm.clocks import set_custom_lmclks

_CANDIDATES = [
    "/home/xilinx/jupyter_notebooks/p145b_wideband",
    "/home/xilinx/jupyter_notebooks/jupyter_notebooks/p145b_wideband",
]
BIT_DIR = next((p for p in _CANDIDATES if os.path.isfile(p + "/p145b_wideband_iq_pl_mod.bit")), None)
if BIT_DIR is None:
    raise RuntimeError("p145b_wideband_iq_pl_mod.bit not found in p145b_wideband")
BIT = BIT_DIR + "/p145b_wideband_iq_pl_mod.bit"


def setup_dac(tile):
    block = tile.blocks[0]
    try:
        tile.DynamicPLLConfig(1, 384.0, 3840.0)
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
    tile.SetupFIFO(True)


print("loading", BIT, os.path.getsize(BIT))
ol = Overlay(BIT)
rfdc = xrfdc.RFdc(ol.ip_dict["rfdc"])
set_custom_lmclks()
setup_dac(rfdc.dac_tiles[2])  # DAC_A = I
setup_dac(rfdc.dac_tiles[0])  # DAC_B = Q
time.sleep(2.0)
print("NCO 0 C2R. Sensing transmitter is on.")
print("Do not open the spectrum-analyzer notebook on this board.")
print("Receiver: paste and run rfsoc2_live_map.py")
