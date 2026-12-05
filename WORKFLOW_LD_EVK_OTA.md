# Laboratory Procedure: 28 GHz OFDM Transmit Path

**Project P145b** — Integrated sensing and communications (ISAC)
George Mason University
RFSoC 4x2 (XCZU48DR), Sivers EVK02001, TI ADC-LD-BB

This is the transmit chain used by the current video and ISAC link. The FPGA builds the OFDM frame, mixes it to a low IF, and plays I and Q out of two DACs. The baluns turn those SMA outputs into the differential pairs the 28 GHz front-end needs. Receive processing is in `README.md` and `docs/ISAC_SIMULTANEOUS.md`.

## 1. Objective

Show the video OFDM waveform at the DAC SMAs, through the baluns, and at 28 GHz. Each of I and Q carries about 600 MHz (537.6 MHz occupied). The combined I and Q bandwidth is about 1.1 GHz. The picture tones sit in about 439–815 MHz, inside the balun passband. The full pedestal on each port, including the edge filler, is about 358–896 MHz.

## 2. Hardware

| Item | Part | Notes |
|---|---|---|
| FPGA | RFSoC 4x2, XCZU48DR | Two kits. This procedure uses the transmit kit |
| mmWave front-end | Sivers EVK02001 | Differential analog I/Q; no IF port; RF 24–29.5 GHz; I/Q bandwidth about 1 GHz |
| Balun | TI ADC-LD-BB (SV600734-A01, Anaren B0430J50100AHF) | 400 MHz–3 GHz; IN 50 Ω single-ended; OUT1/OUT2 100 Ω differential |
| Reference | Lab 10 MHz + splitter | Same 10 MHz into CLK IN on both boards |
| Oscilloscope | Keysight DSOS604A | 50 Ω DC; spectrum from `FFTM(Ch1)` |

| RFSoC port | Tile | Converter | Role |
|---|---|---|---|
| DAC_A | 230 | `dac_tiles[2].blocks[0]`, `vout20` | In-phase |
| DAC_B | 228 | `dac_tiles[0].blocks[0]`, `vout00` | Quadrature |

I and Q leave the FPGA on one fabric clock (`clk_dac2`) and go to DAC tiles 2 and 0. The bitstream turns multi-tile sync on, and the TX cell aligns both tiles to the LMK SYSREF, so the I/Q sample offset is the same every time the transmitter starts.

Each balun converts one single-ended DAC output into one differential EVK pair. It is not an I/Q splitter. Wire OUT1 to + and OUT2 to − on every balun.

## 3. Why the signal is not at zero IF

A zero-IF waveform for this frame would occupy about 0–269 MHz on each SMA. The ADC-LD-BB passband starts at 400 MHz, so that occupancy would be rejected. The EVK02001 has no IF input and its analog I/Q bandwidth is about 1 GHz.

The programmable logic therefore complex-mixes the frame to 627.23 MHz before the DACs. The RFDC NCO stays at 0. The picture tones then sit in about 439–815 MHz, above the balun floor and inside the EVK I/Q bandwidth. Over the air, each of I and Q is about 600 MHz wide. Together they are about 1.1 GHz.

## 4. Numerology

| Parameter | Value |
|---|---|
| Reference | Lab 10 MHz into LMK04832 CLKin0 |
| LMX2594 | 491.52 MHz (LMK reference into the LMX is 245.76 MHz) |
| Analog sample rate | 3440.64 MS/s (7 × 491.52 MHz) |
| RFDC interpolation | ×2 |
| OFDM sample rate | 1720.32 MS/s |
| FFT / cyclic prefix | 2048 / 512 |
| Symbols per frame | 8 (20480 samples, about 11.9 µs) |
| Used subcarriers | 640, spaced 840 kHz |
| Bandwidth on I, and on Q | about 600 MHz (537.6 MHz occupied) |
| Combined I and Q bandwidth | about 1.1 GHz |
| Digital IF | 627.23 MHz (mixer step `1565943398`, one step per sample) |
| Full pedestal | about 358–896 MHz |
| Picture tones | about 439–815 MHz |
| RFDC NCO | 0 |
| Picture dwell | 8192 frames, about 97 ms, then the next picture |

Symbol 0 is known QPSK on all 640 tones. Symbols 1–7 carry a pilot of `1+0j` on every 8th used tone, the picture on the inner tones, and fixed QPSK filler on the edge tones. The grids are `artifacts/tx_video_re.mem` and `artifacts/tx_video_im.mem`, loaded by `hdl/pl_ofdm_mod_video.v`.

## 5. Bitstream and script

| File | Role |
|---|---|
| `bitstream/p145b_wideband_iq_pl_mod_video_onefclk_plsys.bit` (+ `.hwh`) | Transmitter. Built by `tcl/build_iq_pl_mod_video_onefclk_plsys.tcl` |
| `notebooks/rfsoc1_video_tx_onefclk.py` | TX cell. Writes the Path A clocks, loads the bitstream, aligns the DAC tiles, and starts playback |
| `notebooks/video_link.py` | Frame definition. Copy it next to the cell on the board |

Copy the `.bit` and `.hwh` into `/home/xilinx/jupyter_notebooks/p145b_wideband/` and load them together. The cell programs the LMK and LMX itself. Do not use the 384 MHz register tables with this bitstream: the analog frequencies would be wrong.

1. Connect the shared 10 MHz reference to CLK IN.
2. Kernel → Restart, paste `rfsoc1_video_tx_onefclk.py`, and run it.
3. Wait for `video TX on`. The PLL lock LEDs should be on.
4. Interrupting the cell stops the on-screen preview only. The DACs keep playing until the bitstream is replaced or `mute_tx_rf` is called.

## 6. Checks

Oscilloscope channels at 50 Ω DC. Markers on `f1:FFTM(Ch1)`.

### 6.1 DAC SMAs, no balun

FFT span 0–1.2 GHz. Expect a pedestal of about **358–896 MHz** on DAC_A and on DAC_B, not a flat trace near −80 dBFS.

| What you see | What it means |
|---|---|
| Pedestal about 358–896 MHz | This transmitter, Path A clocks |
| Pedestal about 400–1000 MHz | A 1.92 GS/s bitstream is loaded, or the 384 MHz clocks were written |
| Occupancy from 0 Hz | The digital mix is not running |
| Flat noise floor | Playback is not running, or the DAC is muted |

### 6.2 Baluns, no EVK

With the transmitter running, connect one DAC at a time.

1. DAC_A → ADC-LD-BB IN. Measure OUT1, then OUT2, 50 Ω. Terminate the unused output.
2. Repeat for DAC_B and a second balun.

OUT1 and OUT2 should both show the same occupancy, with modest insertion loss. The picture tones (about 439–815 MHz) are inside the balun passband. The lowest edge tones, near 358 MHz, sit at the balun cutoff and will be weaker than the middle of the pedestal.

### 6.3 EVK02001

| Balun | EVK02001 |
|---|---|
| ADC-LD-BB #1 OUT1 / OUT2 | TX I+ / I− |
| ADC-LD-BB #2 OUT1 / OUT2 | TX Q+ / Q− |

Enable transmit in the EVK software. Set the LO to 28 GHz. On a spectrum analyzer each of I and Q is about 600 MHz wide around 28 GHz. The combined I and Q bandwidth is about 1.1 GHz.

A strong image at 28 GHz means I and Q are unbalanced or still skewed by a few samples. Check that with `rfsoc2_video_error_map_cell.py`. Follow the lab RF-safety practice for 28 GHz.

### 6.4 Over the air

Point the transmit EVK at the receive EVK. The receiver procedure is in `README.md` and `docs/ISAC_SIMULTANEOUS.md`. A working link shows `corr` around 1e12 and a checksum-valid picture on `rfsoc2_video_rx_pl_soft.py`.

## 7. What this is not

An earlier measurement used a 1.92 GS/s waveform, a 700.03125 MHz mix, and about 400–1000 MHz on each SMA. Those bitstreams are not the ones this procedure loads. The same mixer step (`1565943398` per sample) becomes 627.23 MHz when the samples play at 1720.32 MS/s, which is what Path A does.
