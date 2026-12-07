# 08 — Transmitter implementation

![Transmitter](images/05_tx.svg)

1. `notebooks/video_link.py` defines picture content, header, training, pilot and QPSK mapping.
2. `hdl/gen_tx_grid.py` generates training/reference memory files; `hdl/gen_tx_video.py` generates the eight picture grids and validates matching training.
3. `hdl/pl_ofdm_mod_video.v` loads frequency-domain grids with `$readmemh`, performs IFFT through `fft2048.v`, adds CP, digitally mixes, scales and stores the waveform; playback repeats each frame.
4. `hdl/ssr_iq_split.v` separates complex samples into I and Q streams for the two DAC tiles.
5. `notebooks/rfsoc1_video_tx_onefclk.py` loads the overlay, programs clocks and RFDC, aligns DACs and starts playback.

Modify the payload definitions and regenerate ROMs to change pictures. Rebuild after HDL or ROM changes. Keep the TX and RX frame layouts consistent. The current architecture plays predefined ROM-based payloads. Inspect RAM widths, fixed-point scaling and the playback state machine before changing the sample rate or repetition count.
