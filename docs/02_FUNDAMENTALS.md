# 02 — Fundamentals

| Term | Meaning in this project |
|---|---|
| RFSoC | Chip combining ARM processors, FPGA logic and high-speed data converters |
| PL / PS | Programmable logic runs DSP; processing system runs Python and controls the FPGA |
| I/Q | Two real components of a complex signal I+jQ |
| DAC / ADC | Convert digital samples to analog voltages and back |
| OFDM | Divide data into many orthogonal frequency tones |
| QPSK | Encode two bits in the signs of the real and imaginary components |
| FFT / IFFT | Convert between time samples and frequency bins |
| CP | Copy the end of a symbol to its beginning to help tolerate multipath |
| Training | Known first symbol used to synchronize and estimate the channel |
| Pilot | Known tone within a data symbol, used for phase correction and sensing |
| IF | Digital frequency shift before conversion, distinct from 28 GHz RF |
| AXI | On-chip interface used for FPGA control and data transfer |
| BRAM | FPGA block memory |
| Bitstream / HWH | FPGA configuration and matching hardware metadata |
| RD map | Power as a function of delay and Doppler |

Communication compensates for the channel to recover bits; sensing examines the channel to discover reflections. A checksum tests consistency, not cryptographic authenticity.
