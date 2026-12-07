# 04 — Software installation

## Build and control computer

1. Install Git and Python 3. Install Vivado 2024.1 with RFSoC device support for FPGA builds.
2. Obtain the Real Digital RFSoC4x2-BSP board files and set the Vivado board repository to their `board_files` directory.
3. Clone the repository. From the repository root, run `python -m venv .venv`, `.venv\Scripts\activate` and `python -m pip install numpy matplotlib scipy` in Windows CMD.
4. Obtain the working PYNQ SD-card image and preserve the matching PYNQ/RFDC driver versions. The board scripts require PYNQ, `xrfdc`, `xrfclk`, NumPy, Matplotlib and IPython.

## Board access

Boot RFSoC 1 and connect it using USB 3.0 networking. Open `http://192.168.3.1:9090`. Boot RFSoC 2 and connect it by Ethernet. In Windows Network Connections (`ncpa.cpl`), set the RX-connected Ethernet adapter to `192.168.0.50` with subnet mask `255.255.255.0`. Open `http://192.168.0.198:9090`. The lab Jupyter password is `xilinx` (username `xilinx` if requested). Keep the lab network isolated and change default credentials before shared-network exposure. The [README](../README.md#5-connect-the-laptop-to-both-rfsocs) gives the full Windows procedure.

## Sivers software

Obtain the complete authorized `cruijff_evk-Release_20211123_1800` package. Extract it, locate `start_win.cmd`, change to its directory and run `start_win.cmd -g`. The package may contain a nested release directory. The working GUI source is `cruijff_a/pythonGUI/viewNotebook.py`; use the package's configured Python environment if launching it directly. Confirm both EVKs are recognized, then configure TX/RX roles, 28 GHz and the recorded beam/gain settings.

## Project files

Obtain both final `.bit` files with their matching `.hwh`. Create `/home/xilinx/jupyter_notebooks/p145b_wideband/` on each board and upload the files listed in [README Section 6](../README.md#6-prepare-the-jupyter-folders).

Record the exact PYNQ image, EVK firmware, board-file revision and driver versions from the working lab installation. These are remaining reproducibility prerequisites listed in [MISSING_FILES.md](../MISSING_FILES.md).
