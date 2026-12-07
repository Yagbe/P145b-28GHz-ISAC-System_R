# 07 — Signal structure

![OFDM frame](images/04_frame.svg)

| Parameter | Final value |
|---|---:|
| FFT / CP | 2048 / 512 samples |
| Occupied tones | 640 |
| Subcarrier spacing | 840 kHz |
| Nominal occupied bandwidth | 537.6 MHz |
| Frame duration | 20,480 samples / 1.72032 GS/s ≈ 11.9 µs |
| Symbols | 1 training + 7 data |
| Pilots | 80 per data symbol, value 1+j0, every eighth used tone |
| Payload locations | 392 per data symbol |
| Fixed filler | 168 per data symbol |

The 64×36 grayscale image has 2304 pixels, each encoded in 2 bits (4608 bits). Add a 48-bit header: magic 0xA55A (16 bits), image index (8), image count (8), XOR checksum (16). Seven data symbols provide 5488 payload-position bits, leaving 832 padding bits. The eight images are predefined. Each is repeated 8192 frames, about 97.5 ms, before advancing. The configured rate is 10.25 pictures/s or 47.3 kb/s unique pixel payload, with successful receiver throughput measured separately.

The 2048 FFT and chosen sample rate yield 840 kHz spacing. A smaller FFT at unchanged rate would have wider spacing and fewer usable bins in the same bandwidth. Larger FFTs incur resource and latency costs. The aggregate across I and Q ports is about 1.1 GHz; the nominal complex waveform bandwidth is 537.6 MHz.
