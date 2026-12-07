# 06 — Run the final demonstration

**Prerequisites:** correct wiring, working board images, EVK software and both final Path A bitstream pairs.

| Board | Bitstream stem | Python |
|---|---|---|
| TX | `p145b_wideband_iq_pl_mod_video_onefclk_plsys` | `rfsoc1_video_tx_onefclk.py` |
| RX | `p145b_wideband_iq_rx_isac_RD_FINE` | `rfsoc2_isac_rd_live.py` |

1. Copy each `.bit` and matching `.hwh` to the corresponding board. Include `video_link.py` and `isac_range.py` where required by the RX script.
2. Connect the shared reference, power up using lab procedures and open TX Jupyter over USB at `http://192.168.3.1:9090` and RX Jupyter over Ethernet at `http://192.168.0.198:9090`. Laptop Ethernet: `192.168.0.50/24`. Login password: `xilinx`.
3. Open the EVK GUI, configure one EVK for TX and the other for RX at 28 GHz; align antennas. Use recorded working beam and gain settings, not guessed values.
4. Restart TX and RX kernels. In the TX notebook run `%run rfsoc1_video_tx_onefclk.py`; wait for `video TX on` and PLL lock.
5. Clear the sensing area, then run `%run rfsoc2_isac_rd_live.py` in the RX notebook. Confirm RD_FINE version `0x15AE0009` (the script may otherwise fall back to an older receiver).
6. Wait for `Background ready`. Check `magic_ok=True`, `hdr_err=0`, `ck_ham=0` on successful acquisitions. Confirm that the fresh checksum-matching acquisition and image counter agree.
7. Introduce a foil-covered reflector; observe the near-zero Doppler marker and continued image updates. Remove it and check whether the marker disappears. Record the geometry and capture logs.
8. To stop safely, use the lab-approved TX mute/disable procedure. Explicitly mute the RF output because FPGA playback continues after the preview cell is interrupted.

Expected display: decoded image, a separate Python diagnostic constellation, and FPGA-generated RD map with Python background subtraction and markers.
