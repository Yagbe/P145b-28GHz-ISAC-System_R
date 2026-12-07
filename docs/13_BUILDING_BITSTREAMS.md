# 13 — Build the FPGA designs

**Prerequisites:** obtain the original `vivado_rfsoc4x2/vivado_rfsoc4x2.xpr` project and its complete dependencies. The final RX Tcl creates a project and requires the local RFSoC board-file directory.

From a clone on the build PC:

```bash
python -m pip install numpy matplotlib scipy
python hdl/gen_tx_grid.py
python hdl/gen_tx_video.py
```

Expected files include `artifacts/tx_grid_re.mem`, `tx_grid_im.mem`, `cos_q15_1024.mem`, `tx_video_re.mem`, `tx_video_im.mem`. The video generator checks that training matches. Confirm successful regeneration and the training-grid consistency check as part of the clean-build acceptance test.

Adjust the `p145b_root` in the TX Tcl and the board-file path in RX Tcl to the local installation. Open Vivado 2024.1, close other open projects, and use its Tcl console from the repository root:

```tcl
source tcl/build_iq_pl_mod_video_onefclk_plsys.tcl
```

Then, in a separate clean Vivado session:

```tcl
source tcl/build_iq_rx_isac_rd_fine.tcl
```

Check synthesis/implementation status, timing, CDC and DRC reports, then preserve matching .bit and .hwh outputs. Compare versions and bench tests before marking a release as working. Publish original known-good bitstreams as release assets if too large for Git. Include checksums and a manifest; keep unverified builds separate from the known-good release.
