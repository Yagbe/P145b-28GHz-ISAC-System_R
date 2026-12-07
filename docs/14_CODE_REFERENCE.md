# 14 — Code navigation

| File | Purpose |
|---|---|
| `hdl/pl_ofdm_mod_video.v` | Final TX waveform build/playback |
| `hdl/pl_ofdm_isac_rd_fine.v` | Final communication and sensing receiver |
| `hdl/fft2048.v` | Scaled radix-2 FFT/IFFT |
| `hdl/iq_capture_core.v` | Paired I/Q capture and CDC status |
| `hdl/ssr_iq_split.v` | I/Q stream packing for two DACs |
| `hdl/axis_capture.v`, `axis_tap.v` | Diagnostic capture and stream copy |
| `hdl/gen_tx_grid.py`, `gen_tx_video.py` | ROM generation |
| `hdl/gen_sense_tables.py`, `.vh` files | Generated transform, training and sensing tables |
| `notebooks/video_link.py` | Payload format, reference decoder and diagnostics |
| `notebooks/rfsoc1_video_tx_onefclk.py` | Final TX control |
| `notebooks/rfsoc2_isac_rd_live.py` | Final RX control, display and detector |
| `notebooks/isac_range.py` | Delay/Doppler unit conversions |
| `notebooks/rfsoc2_video_error_map_cell.py`, `rfsoc2_skew_score_cell.py` | Diagnostic helpers |
| `p145b_wideband_tx/numerology.py`, `ofdm.py` | Grid and numerology helpers, including older defaults |
| `constraints/*.xdc` | Clock-domain and SYSREF constraints |
| Final TX and RX Tcl | Vivado builds |

Legacy implementations remain for comparison: `pl_ofdm_mod.v`, `pl_ofdm_sense.v`, `pl_ofdm_isac_rx.v`, `pl_ofdm_isac_rd.v`, `pl_ofdm_isac_rd_eq.v` and corresponding older scripts. RD_FINE is the final receiver for this guide. Use the Path A clock tables for the final design. Regenerate derived tables through their source scripts. For each modification, record affected TX/RX modules, units, assumptions, validation test and build revision.
