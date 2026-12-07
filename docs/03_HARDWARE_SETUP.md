# 03 — Hardware setup

![Hardware components](images/hardware_components.png)

![Four-balun wiring](images/02_wiring.svg)

| Quantity | Equipment |
|---:|---|
| 2 | Real Digital RFSoC 4×2, XCZU48DR |
| 2 | Sivers EVK02001, one TX and one RX |
| 4 | TI ADC-LD-BB baluns, 400 MHz–3 GHz |
| 1 | 10 MHz laboratory reference and suitable splitter |
| As needed | Matched coax cables, power supplies, USB 3.0 data cable, Ethernet, EVK host connections |

With equipment disabled, connect the two DAC channels to TX balun IN ports. Connect OUT1 to + and OUT2 to − on the matching Sivers differential pair. On RX, connect Sivers I+/I− and Q+/Q− to the corresponding balun OUT1/OUT2 and each IN to its ADC. Connect both CLK IN ports to the shared reference. Keep I and Q distinct and polarity consistent. Check equipment manuals for permissible input levels, terminations and lab RF safety before enabling transmission.

| Port | Converter |
|---|---|
| DAC_A / I | DAC tile 2 block 0, vout20 |
| DAC_B / Q | DAC tile 0 block 0, vout00 |
| ADC_A / I | ADC tile 2 block 1, vin2_23 |
| ADC_B / Q | ADC tile 2 block 0, vin2_01 |

## Laptop connections

| Board | Connection | Jupyter |
|---|---|---|
| RFSoC 1 (TX) | USB 3.0 networking | `http://192.168.3.1:9090` |
| RFSoC 2 (RX) | Ethernet | `http://192.168.0.198:9090` |

Set the laptop Ethernet IPv4 address to `192.168.0.50`, mask `255.255.255.0`. Use one USB-network board and one Ethernet board to keep the two default USB addresses from conflicting. See [README network setup](../README.md#5-connect-the-laptop-to-both-rfsocs).

![Actual reflector test setup](images/bench_reflector.jpeg)

Use the board silkscreens and the wiring table to verify each connector. Add individual connector and reference-splitter photos as part of the equipment inventory.
