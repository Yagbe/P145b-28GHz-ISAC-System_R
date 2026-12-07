# Release prerequisites

The repository contains the HDL, Python scripts, Tcl scripts, constraints, seven HWH files and ROM generators. The following items complete a reproducible release:

- [ ] Final TX `.bit`: `p145b_wideband_iq_pl_mod_video_onefclk_plsys.bit` (matching HWH is tracked).
- [ ] Final RX `.bit`: `p145b_wideband_iq_rx_isac_RD_FINE.bit` (matching HWH is tracked).
- [ ] Complete original TX Vivado project `vivado_rfsoc4x2/` and required sources.
- [ ] ROM memory files or a tested regeneration run.
- [ ] Configurable build paths and RFSoC4x2-BSP revision.
- [ ] Exact PYNQ image, driver versions, authorized EVK package, firmware and recorded beam/gain settings.
- [ ] Known-good checksum-matching captures, raw test data and Vivado timing/utilization reports.
- [ ] Final report and presentation.
- [ ] Independent clean-install, clean-build and bench acceptance tests.

Hardware reference images, actual bench photographs and selected RD screenshots are included in `docs/images/`. At repository commit `0215b1748eaab8f053fa02e0fb194a256ff4f67e`, the main branch and releases contained no FPGA `.bit` files. Obtain the original known-good files from the lab and verify the pairs before running the demonstration. For large files, use GitHub Release assets and record their SHA-256 checksums.
