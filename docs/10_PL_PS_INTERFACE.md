# 10 — PL/PS interface

![AXI interface](images/07_axi.svg)

AXI-Lite provides memory-mapped configuration and readout. Python writes controls (including arm and configuration), polls status and reads completed results. All offsets are relative to the receiver peripheral base address in the overlay.

| Offset | Purpose |
|---|---|
| 0x0000 | Control/status register area |
| 0x2000 | Checksum-valid image |
| 0x3000 | Soft image |
| 0x4000 | Delay profile |
| 0x5000 | Difference profile |
| 0x6000 | Baseline profile |
| 0x8000 | RD map start (RD_FINE ends at 0x17FFF) |

Read the register definitions in `pl_ofdm_isac_rd_fine.v` and the `REG` dictionary in `rfsoc2_isac_rd_live.py` together. The separate AXI DMA path transfers raw ADC samples for the diagnostic constellation. The PL calculates the map; Python handles background subtraction, target selection and visualization. Keep the HDL register layout and Python register definitions consistent.
