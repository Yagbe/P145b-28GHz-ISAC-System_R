> **Final release snapshot — December 2026.** This package is derived from the [original development repository](https://github.com/Yagbe/p145b-28Ghz-ISAC-System) at [commit 88ecc596](https://github.com/Yagbe/p145b-28Ghz-ISAC-System/commit/88ecc5965d901c70653541c5764692bd71bf54dd). The original repository is private and retains its development history for authorized academic review. Release packaging and documentation are AI-assisted; commit attribution does not establish individual engineering contributions.
>
> **Project team:** Ghalib Kayal, Miguel Trinidad, Adam Manuel.
>
> **Release status:** Partial until the source files and binary artifacts have been transferred and verified. Original build artifacts remain in the development repository.

# P145b — 28 GHz ISAC on two RFSoC 4x2 boards

George Mason University senior design, project P145b.

One OFDM waveform does two jobs over a 28 GHz link:

* **Sensing (radar):** the receiver builds a range-Doppler map from the known training symbols.
* **Communication (video):** the same frame structure carries eight 64×36 pictures that the receiver decodes and checks with a checksum.

The picture decode and the range-Doppler map run in the FPGA fabric (PL). The ARM side (Python in Jupyter) loads bitstreams, programs the clocks and RF data converters, starts the PL engines, and plots the results. The constellation panel in the live cell is the exception: it is equalized in Python from a separate capture.

---

## Hardware

| Item | Part | Notes |
|---|---|---|
| FPGA boards | 2× AMD RFSoC 4x2 (XCZU48DR) | RFSoC 1 = transmitter, RFSoC 2 = receiver |
| mmWave front ends | 2× Sivers EVK02001 | 28 GHz, differential analog I/Q in and out |
| Baluns | 4× TI ADC-LD-BB | 400 MHz–3 GHz, single-ended IN ↔ differential OUT1/OUT2 |
| Reference | Lab 10 MHz + splitter | Same 10 MHz into CLK IN on both boards (“Path A”) |

## Cabling

```
Lab 10 MHz ──► splitter ──┬──► RFSoC 1 CLK IN
                          └──► RFSoC 2 CLK IN

RFSoC 1 DAC_A (I) ──► balun IN | OUT1 ──► Sivers TX I+   OUT2 ──► Sivers TX I−
RFSoC 1 DAC_B (Q) ──► balun IN | OUT1 ──► Sivers TX Q+   OUT2 ──► Sivers TX Q−

Sivers RX I+ ──► OUT1 | balun IN ──► RFSoC 2 ADC_A (I)      (Sivers RX I− ──► OUT2)
Sivers RX Q+ ──► OUT1 | balun IN ──► RFSoC 2 ADC_B (Q)      (Sivers RX Q− ──► OUT2)
```

* Wire all four baluns the same way (OUT1 to +, OUT2 to −). Swapping one pair, or swapping I and Q, flips the spectrum and the video decode fails.
* Converter mapping in the code: DAC_A = DAC tile 2, DAC_B = DAC tile 0, ADC_A = ADC tile 2 block 1, ADC_B = ADC tile 2 block 0.

---

## Signal design

| Parameter | Value |
|---|---|
| Converter rate (DAC and ADC) | 3440.64 MS/s (7 × 491.52 MHz) |
| OFDM sample rate | 1720.32 MS/s (×2 interpolation in the RFDC) |
| FFT size / cyclic prefix | 2048 / 512 |
| Symbols per frame | 8 (symbol 0 = known QPSK training, 1–7 = data) |
| Frame length | 20480 samples |
| Used subcarriers | 640 (pilots every 8th used bin) |
| Bandwidth on I, and on Q | about 600 MHz (537.6 MHz occupied, 640 × 840 kHz) |
| Aggregate I/Q port bandwidth (not occupied RF bandwidth) | about 1.1 GHz |
| Digital IF | 627.23 MHz. Full pedestal on each port ≈ 358–896 MHz; the picture tones (inner bins) sit in ≈ 439–815 MHz |
| Modulation | QPSK |
| RF | 28 GHz (Sivers EVK02001) |

The IF is applied digitally in the PL and the RFDC NCO stays at 0. The picture tones (about 439–815 MHz) sit above the balun floor at 400 MHz. The lowest edge tones, near 358 MHz, are at that cutoff and come through weaker.

**Video payload.** Each frame carries one picture: a 16-bit magic word (`0xA55A`), an 8-bit picture index, an 8-bit count, a 16-bit checksum, then 64×36 pixels at 2 bits each (four gray levels). The transmitter ROM holds eight pictures and plays each one for 8192 frames (about 97 ms) before stepping to the next. The receiver only reports a picture as recovered when the checksum matches.

---

## Running the video demo

Copy the `.bit` and matching `.hwh` together, plus `notebooks/video_link.py`, into the Jupyter folder on each board.

| Board | Bitstream | Script |
|---|---|---|
| RFSoC 1 (TX) | `bitstream/p145b_wideband_iq_pl_mod_video_onefclk_plsys.bit` | `notebooks/rfsoc1_video_tx_onefclk.py` |
| RFSoC 2 (RX) | `bitstream/p145b_wideband_iq_rx_isac_SOFT.bit` | `notebooks/rfsoc2_video_rx_pl_soft.py` |

1. Plug in the shared 10 MHz reference. Turn on both Sivers boards at 28 GHz (TX enabled on one, RX enabled on the other) and point the antennas at each other.
2. **TX:** Kernel → Restart, paste `rfsoc1_video_tx_onefclk.py`, run it, and wait for `video TX on`. Interrupting the cell only stops the preview; RF stays on.
3. **RX:** Kernel → Restart, paste `rfsoc2_video_rx_pl_soft.py`, and run it. It searches a few carrier offsets, keeps the best one, and then loops: arm the PL, read the decoded picture, show it next to a QPSK constellation.

**What a good run looks like in the RX log:**

* PLL LEDs on, `RATE=0xffffffff`, `delay=256`
* `corr` around 1e12
* `magic_ok=True`, `hdr_err=0`, `ck_ham=0` for checksum matching; nonzero `ck_ham` indicates mismatch
* constellation with four tight clusters on the red markers

**If it looks bad:**

| Symptom | Likely cause | What to do |
|---|---|---|
| `corr` well below ~1e12 | Weak link | Re-aim antennas, shorten distance, check Sivers gain/beam |
| `corr` ~1e6–1e7 | No signal | TX not running, or a cable is off |
| `magic_ok=False` on every frame, lines through the picture | A fixed I/Q sample offset between the two DAC tiles | Restart the TX cell; the offset is the same each start |
| Constellation says `conj True` with a clean cloud | Spectrum flipped | One balun pair or the I/Q cables are swapped |

The video TX bitstream turns multi-tile sync on, and the TX cell aligns DAC tiles 0 and 2 to SYSREF, so the I/Q sample offset is the same every time the TX starts. Once the picture looks clean, leave the TX running.

## Simultaneous video + sensing (ISAC)

The video receivers also do sensing on the same frames as the picture. The transmitter is the same video TX as above.

| RX bitstream | Script | Sensing output |
|---|---|---|
| `p145b_wideband_iq_rx_isac_SOFT.bit` | `rfsoc2_isac_live.py` | 512-bin delay profile in centimeters |
| `p145b_wideband_iq_rx_isac_RD_FINE.bit` | `rfsoc2_isac_rd_live.py` | 8×2048 range-Doppler map, about 17 cm per column |
| `p145b_wideband_iq_rx_isac_RD_EQ.bit` / `_RD.bit` | `rfsoc2_isac_rd_live.py` | 8×512 range-Doppler map, about 70 cm per column |

`rfsoc2_isac_rd_live.py` shows three panels: the picture decoded in the FPGA, a QPSK constellation, and the range-Doppler map with the empty-scene background removed and up to two object markers.

Details, range math, and Doppler limits: [`docs/ISAC_SIMULTANEOUS.md`](docs/ISAC_SIMULTANEOUS.md). Frame diagrams: `python notebooks/isac_frame_diagram.py`.

## Running the sensing (radar) demo

| Board | Bitstream | Script |
|---|---|---|
| RFSoC 1 (TX) | `bitstream/p145b_wideband_iq_pl_mod.bit` | `notebooks/rfsoc1_sense_tx.py` |
| RFSoC 2 (RX) | `bitstream/p145b_wideband_iq_rx_sense.bit` | `notebooks/rfsoc2_live_map.py` |

Restart both kernels, start the TX, then the RX. The RX finds the frame period by trying autocorrelation lags and keeping the one with the highest PL peak power, then plots the range-Doppler map built in the PL. This demo uses the older 384 MHz clock setup rather than Path A.

---

## Repository layout

| Folder | Contents |
|---|---|
| `hdl/` | Verilog for the PL: `pl_ofdm_mod_video.v` (video TX), `pl_ofdm_mod.v` (sensing TX), `pl_ofdm_isac_rx.v` (video RX: sync, FFT, channel estimate, QPSK demap, checksum), `pl_ofdm_isac_rd*.v` (video RX plus range-Doppler map), `pl_ofdm_sense.v` (range-Doppler engine), `fft2048.v`, capture and stream helpers, and the Python generators for the ROM/table files |
| `tcl/` | Vivado 2024.1 build scripts, one per bitstream (`build_iq_pl_mod_video_onefclk_plsys.tcl`, `build_iq_rx_isac_rd_fine.tcl`, `build_iq_rx_sense.tcl`, …) |
| `constraints/` | Clock-domain crossing constraints |
| `bitstream/` | Built `.bit` / `.hwh` pairs for the video, range-Doppler, and sensing demos |
| `notebooks/` | Jupyter cells for the boards. `rfsoc1_*` run on the TX board, `rfsoc2_*` on the RX board. `video_link.py` defines the frame, the pictures and a Python reference decoder |
| `p145b_wideband_tx/` | Numerology and OFDM grid helpers used by the ROM generators in `hdl/` |

Useful helper cells on the RX board (run in the same kernel after the RX script, then Interrupt it):

* `rfsoc2_video_error_map_cell.py` — bit-error map against the known pictures
* `rfsoc2_skew_score_cell.py` — scores the I/Q offset from the error-map cell

## Building bitstreams

Open Vivado 2024.1 for RFSoC (`vivado.bat`) and source the matching script from `tcl/`, for example:

```
source tcl/build_iq_pl_mod_video_onefclk_plsys.tcl
```

Each script writes its own `.bit`/`.hwh` into `bitstream/` and stops if its output name matches one of the other bitstreams. Only run one build at a time. The range-Doppler receivers are `tcl/build_iq_rx_isac_rd.tcl`, `tcl/build_iq_rx_isac_rd_eq.tcl`, and `tcl/build_iq_rx_isac_rd_fine.tcl`.

## Clocking (Path A)

Both boards program the same LMK04832 (10 MHz on CLKin0) and LMX2594 (491.52 MHz) settings, and both RF data converters run at 3440.64 MS/s. Because the two boards share one reference, the receiver sees exactly 20480 samples per frame, so no sample-rate stretching is needed (`RATE=0xffffffff`). See `notebooks/RFSOC_EXT_REF_CLOCK.md` for the wiring.


## Experimental limitations

Selected diagnostic EVM measurements were 14%, 34% and 36%. Excess-path markers appeared at approximately 17 cm and 35 cm. The 17.4 cm bin spacing is distinct from the theoretical excess-path resolution of 55.8 cm (537.6 MHz occupied bandwidth). The configured image rate is 10.25 images/s and calculated payload rate is 47.3 kb/s; verified receiver throughput and BER versus SNR remain to be characterized. Background subtraction and marker selection run in Python. Verify checksum status for each acquisition.
