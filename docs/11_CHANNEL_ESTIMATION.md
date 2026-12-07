# 11 — Channel estimation and equalization

The first symbol carries a known QPSK grid. For each used subcarrier, H is proportional to Y0 × conj(X0). The FPGA uses sign flips and a fixed scale factor for unit QPSK. For communication, form the average of 16 neighboring occupied tones (edge tones retain raw H). Multiply received Y by conj(Havg), preserving the correct QPSK quadrant without dividing by small channel magnitudes. Pilot observations provide a common phase reference; multiply by its conjugate before slicing signs.

Sensing retains raw H and the known-pilot observations rather than the smoothed communication channel. The smoothing assumption can fail in a frequency-selective channel. Future work may compare MMSE, interpolation, adaptive estimates and fixed-point precision against measured EVM and BER. Source: `hdl/pl_ofdm_isac_rd_fine.v`, `notebooks/video_link.py` and `docs/ISAC_SIMULTANEOUS.md`.
