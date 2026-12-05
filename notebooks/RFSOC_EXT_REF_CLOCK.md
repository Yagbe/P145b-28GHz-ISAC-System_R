# Path A: shared external reference on two RFSoC 4x2 boards

## Why

By default each RFSoC 4x2 runs from its own on-board crystal → LMK → LMX → converters. The two boards drift relative to each other, so the RX has to search for the OFDM frame period on every capture.

In Path A the same lab 10 MHz reference goes into the CLK IN SMA on both boards, and the LMK04832 on each board locks to it. Both boards then derive their sample clocks from one reference, so the frame period seen by the RX is fixed.

## Clock plan

| Item | Value |
|------|-------|
| Reference | Lab 10 MHz into CLK IN on both boards (LMK04832 CLKin0) |
| LMX2594 output | 491.52 MHz |
| Converter rate (DAC and ADC) | 3440.64 MS/s (7 × 491.52 MHz) |
| OFDM sample rate | 1720.32 MS/s |
| RX samples per frame | exactly 20480 (`RATE=0xffffffff`, no stretching) |

The video and ISAC scripts write these LMK/LMX settings themselves (CASPER LMK table and LMX 491.52 table) before loading the RFDC: `rfsoc1_video_tx_onefclk.py`, `rfsoc2_video_rx_pl_soft.py`, `rfsoc2_isac_live.py`, and `rfsoc2_isac_rd_live.py`. The PLL lock LEDs on both boards should be on after one of those scripts runs.

## Hardware

| Item | Role in Path A |
|------|----------------|
| 2× RFSoC 4x2 PYNQ | Sample clocks; CLK IN wired on both |
| 2× Sivers EVK02001 | RF front end only (unchanged) |
| 2× TI SV600724 | IF/balun only (unchanged) |
| Lab reference + splitter | One source feeding both CLK INs |

## Wiring

1. Find the CLK IN (or ADC/REF CLK IN) SMA on each RFSoC 4x2.
2. Source: lab 10 MHz reference output (available on most spectrum analyzers and signal generators). A 122.88 MHz source can be used with the 384 MHz demos below if the LMK external-reference table is made for it.
3. Use a resistive splitter (or a matched T with equal cable lengths) so both boards get the same signal.
4. Level: about 0 to +10 dBm into 50 Ω. Check the board manual for the maximum.
5. Leave the EVK and balun RF cables as in the sensing demo.

```
   [Lab 10 MHz OUT] ──► [splitter] ──► RFSoC1 CLK IN
                              └──► RFSoC2 CLK IN
```

## 384 MHz sensing demo

The sensing demo (`rfsoc1_sense_tx.py` + `rfsoc2_live_map.py`) writes the 384 MHz clocks itself: the on-board 122.88 MHz LMK table and the LMX2594 at 384 MHz. It does not use the Path A 491.52 MHz tables.

1. Kernel → Restart on TX and RX.
2. Run `rfsoc1_sense_tx.py`, then `rfsoc2_live_map.py`.
3. A typical lock is period 13804 with peak power 64080. Over several grabs the period should stay within about ±4 samples and not jump between the 138xx, 16298, and 170xx families.

## Failure modes

| Symptom | Likely cause |
|---------|--------------|
| No lock / clocks fail | CLK IN unplugged, wrong SMA, level too low or too high |
| One board OK, the other not | Splitter or cable connected on one side only |
| Period still jumps between families | LMK still on the crystal table; external-reference registers not loaded |
| Sensing peak power ~100 with the video TX | Wrong pairing: the `rfsoc2_live_map.py` power lock only works with the sensing TX |

## Not the same as

- RFDC NCO / fine mixer frequency shift: moves the carrier only and does not give the boards a shared sample clock.
- Sivers LO sync: helps at RF but does not synchronize the RFSoC sample clocks.
