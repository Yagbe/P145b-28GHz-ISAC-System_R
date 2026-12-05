# Simultaneous video + sensing (ISAC)

The same OFDM frame carries the video and is used for sensing. Everything below runs in the FPGA on every capture; Python only loads the bitstream, arms the PL, reads the results and plots them.

## Frame

| Item | Value |
|---|---|
| FFT / cyclic prefix | 2048 / 512 samples, 2560 samples per symbol |
| Symbols per frame | 8 (20480 samples, about 11.9 µs at 1720.32 MS/s) |
| Used subcarriers | 640, spaced 840 kHz. About 600 MHz on I and on Q (537.6 MHz occupied). Combined I and Q bandwidth about 1.1 GHz |
| Symbol 0 | Known QPSK training symbol on all 640 subcarriers |
| Symbols 1–7 | Pilot `1+0j` on every 8th used subcarrier (80 per symbol), header and pixel bits on the inner subcarriers, fixed QPSK filler on the edges |

## Receiver chain

1. Frame sync and carrier-offset removal.
2. FFT of each symbol.
3. Channel estimate from the training symbol: `H = Y0 · conj(X0) · √2`. X0 is unit-power QPSK, and the √2 is applied by multiplying by ±1 ± j, so the operation is only sign flips.
4. **Video:** average `H` over 16 neighboring subcarriers, equalize symbols 1–7, remove the common phase with the pilots, slice the QPSK bits, check the header and checksum, and write the picture to BRAM.
5. **Sensing:** use the raw `H` (symbol 0) and the received pilots (symbols 1–7), fill the other subcarriers from the nearest pilot, run an 8-point Doppler DFT across the symbols and an IFFT across the subcarriers. The result is an 8-row range-Doppler power map.

## Receivers

| Bitstream | HDL | Version | Sensing output |
|---|---|---|---|
| `p145b_wideband_iq_rx_isac_SOFT.bit` | `hdl/pl_ofdm_isac_rx.v` | `0x15AC0003` | 512-bin delay profile with optional baseline difference |
| `p145b_wideband_iq_rx_isac_RD.bit` | `hdl/pl_ofdm_isac_rd.v` | `0x15AE0004` | 8×512 range-Doppler map, every 4th delay sample (about 70 cm per column) |
| `p145b_wideband_iq_rx_isac_RD_EQ.bit` | `hdl/pl_ofdm_isac_rd_eq.v` | `0x15AE0005` | Same map as RD, plus the 16-subcarrier channel averaging for the video |
| `p145b_wideband_iq_rx_isac_RD_FINE.bit` | `hdl/pl_ofdm_isac_rd_fine.v` | `0x15AE0009` | 8×2048 map, every delay sample (about 17 cm per column) |

All of them pair with the same transmitter:

| Board | Bitstream | Script |
|---|---|---|
| TX | `p145b_wideband_iq_pl_mod_video_onefclk_plsys.bit` | `notebooks/rfsoc1_video_tx_onefclk.py` |
| RX (delay profile) | `p145b_wideband_iq_rx_isac_SOFT.bit` | `notebooks/rfsoc2_isac_live.py` |
| RX (range-Doppler) | RD_FINE, RD_EQ or RD | `notebooks/rfsoc2_isac_rd_live.py` |

`rfsoc2_isac_rd_live.py` uses RD_FINE if it is on the board, otherwise RD_EQ, otherwise RD.

The range-Doppler map is double-buffered at `0x8000` in the receiver's AXI space (`0x8000–0xBFFF` for the 8×512 map, `0x8000–0x17FFF` for the 8×2048 map). Zero delay is column 256 (or 1024 for RD_FINE) and 0 Hz Doppler is row 4.

## Range and Doppler

Range helpers are in [`notebooks/isac_range.py`](../notebooks/isac_range.py).

- The link is bistatic, so the map axis is the **extra path**: (TX → object → RX) minus the direct TX → RX path.
- One delay sample at 1720.32 MS/s is about 17.4 cm of extra path.
- Range resolution uses the occupied bandwidth on one port, 537.6 MHz, which is about 600 MHz: about 56 cm of extra path. Two objects closer than that in extra path merge into one peak. I and Q together are about 1.1 GHz. The full pedestal on each port is about 358–896 MHz. The picture tones, the inner bins, sit in about 439–815 MHz.
- For an object halfway between antennas spaced `D` apart, an extra path `ΔL` puts it at a height `h = sqrt(((D + ΔL)/2)² − (D/2)²)` off the direct line.
- Eight symbols give a coherent time of about 12 µs, so the Doppler rows are about 84 kHz apart. Slow motion in the lab stays in the 0 Hz row; the Doppler axis is mainly useful for checking that a peak is stationary.

## Background and markers (RD live cell)

1. With the table empty, the cell averages 30 maps and stores that as the background.
2. Every new map has the background subtracted and is normalized so its strongest bin is 0 dB.
3. A red marker is drawn on a peak in rows 3–5 that is at least 8× the map median and stays in the same column (±1) for 5 frames in a row.
4. Up to two markers are shown; they must be at least 8 columns apart (about 1.4 m of extra path on RD_FINE).

## Building

Close any other Vivado window first; a second Vivado session makes `create_bd_design` fail.

```
source tcl/build_iq_rx_isac_rd_fine.tcl
```

`tcl/build_iq_rx_isac_rd.tcl` and `tcl/build_iq_rx_isac_rd_eq.tcl` build the other two receivers the same way. Each writes its own `.bit`/`.hwh` into `bitstream/`.

## Over-the-air test (stationary object)

1. Shared 10 MHz on both CLK IN ports, TX cell running.
2. Start the RX cell with nothing in front of the antennas and let it record the background.
3. Place a foil-covered object in the beam. A peak should appear to the right of zero delay and a marker should lock on after 5 frames.
4. Remove the object; the peak and marker should go away.
5. The video panel keeps updating the whole time, which shows communication and sensing are running on the same frames.
