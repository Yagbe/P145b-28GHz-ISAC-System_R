# 09 — Receiver implementation

![Receiver](images/06_rx.svg)

`iq_capture_core.v` stores paired ADC beats into dual-clock RAM; validity flags catch mismatches, gaps and timeouts. `pl_ofdm_isac_rd_fine.v` applies digital downconversion, optional resampling, training correlation and OFDM FFTs. `fft2048.v` implements a scaled radix-2 transform. The same acquisition feeds two branches:

- Communication: estimate H from training, average 16 tones, multiply by conjugate H, correct phase with pilots, slice bits, verify header and XOR checksum, publish image.
- Sensing: use raw training H and pilots, fill nonpilot locations from nearest pilot, compute Doppler DFT then range IFFT and power, store the 8×2048 map.

The receiver follows a capture-and-process architecture; capture rate and successful throughput are measured separately. The PS arms it and reads results. Inspect the receiver header comments for the state sequence, status flags, memory map and version. The RX Python script may also collect a separate DMA capture for the diagnostic constellation.
