# 12 — Range-Doppler sensing

![Bistatic geometry](images/08_bistatic.svg)

A reflection travels TX → object → RX. With the direct path as the reference, excess path ΔL = d1 + d2 − d0. Many positions can share the same bistatic excess path; additional measurements are required for localization.

The PL constructs 8×2048 power values from raw training and pilot observations. Zero delay is column 1024; zero Doppler is row 4. With Fs = 1.72032 GHz, c/Fs ≈ 17.4 cm per delay bin. With B = 537.6 MHz, c/B ≈ 55.8 cm theoretical excess-path resolution. The bin spacing determines the sampled delay grid; bandwidth determines theoretical resolution. The coherent observation time is approximately 11.9 µs, giving about 84 kHz Doppler spacing. The current system is suited to stationary-object sensing.

## Recorded range-Doppler captures

![Near reflector](images/capture_near_17cm.jpeg)

Near reflector: approximately 17 cm (one delay bin). Diagnostic EVM 0.36; `ck_ham 3`.

![Far reflector](images/capture_far_35cm.jpeg)

Far reflector: approximately 35 cm (two delay bins). Diagnostic EVM 0.34; `ck_ham 1`.

## Detection in Python

Python averages 30 empty-scene maps, subtracts the background, then displays markers for persistent peaks: five maps, at least 8× median, rows near zero Doppler, at most two markers, separated by at least eight columns. The settings are configurable detector heuristics. See `notebooks/rfsoc2_isac_rd_live.py`, `notebooks/isac_range.py` and `hdl/pl_ofdm_isac_rd_fine.v`.

For the ruler comparisons and checksum interpretation, see [validation](16_VALIDATION_AND_FUTURE_WORK.md).
