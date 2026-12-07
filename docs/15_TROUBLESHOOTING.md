# 15 — Troubleshooting and verification

| Symptom | First check | Next check |
|---|---|---|
| Bitstream not found | Correct directory and matching HWH | Obtain known-good release |
| PLL not locked | Shared 10 MHz and reference wiring | Correct final clock tables |
| No correlation / weak signal | EVK mode, cables, beam alignment | DAC spectrum, gain and balun polarity |
| Persistent checksum mismatch | I/Q skew and polarity | CFO and channel equalization |
| Spectrum flipped | I/Q swap or differential polarity | Diagnostic conjugation indicator |
| No target marker | Empty-scene baseline, placement | Peak threshold and persistence |
| Wrong range scale | RD_FINE version, sample rate and stride | Direct-path reference and ruler geometry |
| Build fails | Missing TX project, ROMs or board files | Hardcoded paths, Vivado version and logs |

Bring up one stage at a time: clock lock → DAC spectrum → baluns → EVK link → training correlation → checksum → RD output. Verify communication with fresh matching checksums and evaluate the sensing marker against measured geometry. Keep raw logs, exact settings and known-good bitstreams before changing parameters.
