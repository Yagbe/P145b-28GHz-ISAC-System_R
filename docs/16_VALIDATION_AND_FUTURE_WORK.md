# 16 — Validation and research continuation

## Recorded laboratory tests

![Empty scene and foil-covered object](images/empty_vs_reflector.png)

The empty scene has no persistent target marker in the displayed capture. Introducing the foil-covered object produces a marker near zero Doppler. The screenshots show image display alongside the sensing output.

![Near reflector geometry](images/test_near_geometry.png)

Near placement: the rounded ruler lengths are R1 ≈ 32 cm, R2 ≈ 32 cm and D ≈ 52 cm. These rounded values give 12 cm of excess path; the supplied figure reports an estimated 13 cm. The RD map shows about 17 cm. The ruler measurements are approximate.

![Far reflector geometry](images/test_far_geometry.png)

Far placement: R1 ≈ 44 cm, R2 ≈ 44 cm and D ≈ 52 cm give 36 cm of excess path. The RD map shows about 35 cm.

| Condition | Diagnostic EVM | Displayed ck_ham | Marker |
|---|---:|---:|---|
| Empty scene | 0.36 | 4 | No persistent marker in capture |
| Near reflector | 0.36 | 3 | About 17 cm |
| Far reflector | 0.34 | 1 | About 35 cm |

The project report also records a selected 0.14 EVM measurement. The supplied screenshots show nonzero checksum Hamming distances. They support the sensing demonstration and show the image display, while communication integrity is assessed using fresh checksum-matching captures (`ck_ham=0`) and the image counter. The approximately 17.4 cm sampling grid and 55.8 cm theoretical resolution are separate quantities; these two approximate ruler comparisons are preliminary measurements. Configured unique payload rate is about 47.3 kb/s; receiver throughput and BER require further characterization.

## Acceptance procedure

1. Start with powered-off equipment and the handover files.
2. Verify board access, PLL lock and the correct RD_FINE version.
3. Record fresh checksum-matching image acquisitions and the image counter.
4. Record the empty scene, then introduce, reposition and remove the stationary reflector.
5. Record path geometry, beam/gain settings, logs, EVM and RD captures.
6. Rebuild both bitstreams from a clean clone and repeat the operating tests.

## Research directions

Characterize BER and throughput, detection probability and false alarms, improve channel estimation, coherently process multiple frames for finer Doppler resolution, support live payloads, add adaptive beam selection, implement authentication and integrity protection, and migrate detector processing into the PL.

## Remaining evidence

Archive known-good checksum-matching captures, raw experimental data, exact beam/gain settings, Vivado timing and utilization reports, and the final report and slides. The supplied bench photos and measurement screenshots are retained in their original form.
