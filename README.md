# P145b — 28 GHz Integrated Sensing and Communication

George Mason University · Senior Design P145b

Repository maintainer: [@Yagbe](https://github.com/Yagbe)

**Project team:** Ghalib Kayal, Miguel Trinidad, Adam Manuel  
**Faculty advisor:** Dr. Kai Zeng

This project uses two RFSoC 4×2 boards and two Sivers EVK02001 front ends to transmit grayscale images and detect stationary objects with a shared OFDM waveform over a 28 GHz wireless link. The FPGA transmitter generates the waveform; the FPGA receiver decodes the image and builds a range-Doppler (RD) map. Python configures the hardware, reads the results and displays the measurements.

![System architecture](docs/images/01_system.svg)

## Contents

1. [Understand the system](#1-understand-the-system)
2. [Collect the hardware and project files](#2-collect-the-hardware-and-project-files)
3. [Install the software](#3-install-the-software)
4. [Wire the hardware](#4-wire-the-hardware)
5. [Connect the laptop to both RFSoCs](#5-connect-the-laptop-to-both-rfsocs)
6. [Prepare the Jupyter folders](#6-prepare-the-jupyter-folders)
7. [Configure the Sivers front ends](#7-configure-the-sivers-front-ends)
8. [Start the transmitter](#8-start-the-transmitter)
9. [Start the receiver](#9-start-the-receiver)
10. [Verify communication and sensing](#10-verify-communication-and-sensing)
11. [Understand the implementation](#11-understand-the-implementation)
12. [Modify and rebuild the design](#12-modify-and-rebuild-the-design)
13. [Troubleshoot and shut down](#13-troubleshoot-and-shut-down)
14. [Documentation and research continuation](#14-documentation-and-research-continuation)

## 1. Understand the system

Integrated sensing and communication (ISAC) uses a common signal for transferring data and measuring the surrounding environment. RFSoC 1 is the transmitter (TX). RFSoC 2 is the receiver (RX). Each RFSoC contains an ARM processing system (PS), programmable logic (PL) and high-speed RF data converters (RFDC). The PS runs Python in Jupyter, while the PL performs the waveform and receiver DSP. The two Sivers boards convert between analog I/Q and the 28 GHz radio link.

- I and Q are the real and imaginary parts of the complex waveform.
- OFDM divides the waveform into frequency subcarriers; QPSK encodes two bits per data subcarrier.
- A known training symbol and known pilots help the receiver estimate the channel and correct phase errors.
- Communication uses the channel estimate to recover image bits. Sensing uses the channel observations to estimate excess path and Doppler.

Read [fundamentals](docs/02_FUNDAMENTALS.md) for the terms used throughout the project.

## 2. Collect the hardware and project files

![Hardware components](docs/images/hardware_components.png)

| Quantity | Hardware | Role |
|---:|---|---|
| 2 | Real Digital RFSoC 4×2 (XCZU48DR) | TX and RX processing |
| 2 | Sivers EVK02001 | 28 GHz TX and RX |
| 4 | TI ADC-LD-BB balun boards, 400 MHz–3 GHz | Single-ended/differential I/Q conversion |
| 1 | 10 MHz lab reference and compatible splitter | Common sample-clock reference |
| 2 | RFSoC power supplies and bootable PYNQ SD cards | Board startup |
| 2 | EVK power and control connections | Front-end operation |
| 1 each | USB 3.0 data cable and Ethernet cable | TX and RX Jupyter connections |
| As required | SMA coax cables, rated terminations, reflector and ruler | Signal routing and tests |

Download the repository on the Windows build/control computer:

```cmd
git clone https://github.com/Yagbe/P145b-28GHz-ISAC-System_R.git
cd P145b-28GHz-ISAC-System_R
```

The GitHub ZIP download is also suitable for reading and running the Python scripts. A known-good `.bit` file and matching `.hwh` are required for each board. The HWH files are already tracked; the original FPGA binaries and TX Vivado project need to be obtained from the project handover files. See [release prerequisites](MISSING_FILES.md). For an existing lab setup, retain the working PYNQ SD cards and bitstreams before attempting any rebuild.

| Board | Final bitstream stem | Control script |
|---|---|---|
| TX | `p145b_wideband_iq_pl_mod_video_onefclk_plsys` | `notebooks/rfsoc1_video_tx_onefclk.py` |
| RX | `p145b_wideband_iq_rx_isac_RD_FINE` | `notebooks/rfsoc2_isac_rd_live.py` |

Both bitstream stems require the `.bit` and `.hwh` extensions. The final RX version is `0x15AE0009` (8×2048 RD map). The earlier sensing-only and 512-bin receivers are separate configurations.

## 3. Install the software

On the Windows computer, install Git and Python 3, and install Vivado 2024.1 with Zynq UltraScale+ RFSoC device support if rebuilding the FPGA. Obtain the Real Digital RFSoC4x2-BSP board files, and configure Vivado to find their `board_files` directory. For the demonstration alone, a working pair of FPGA binaries and compatible PYNQ boards are sufficient.

For ROM generation and offline processing, open CMD from the repository root:

```cmd
python -m venv .venv
.venv\Scripts\activate
python -m pip install numpy matplotlib scipy
```

The existing `requirements.txt` lists NumPy. The waveform generators and diagnostic paths also use Matplotlib and, for certain functions, SciPy. The board scripts import PYNQ, `xrfdc`, `xrfclk`, NumPy, Matplotlib and IPython. Preserve the working board image and drivers; their exact versions should be recorded in the lab configuration sheet before updating them.

Obtain the Sivers EVK package `cruijff_evk-Release_20211123_1800` from the lab or authorized vendor. Extract the complete package, including its `cruijff_a/pythonGUI` directory. The launch steps are in [Section 7](#7-configure-the-sivers-front-ends). Install the vendor's USB drivers if required by the package.

See [software installation](docs/04_SOFTWARE_INSTALLATION.md) for the board and host setup.

## 4. Wire the hardware

Switch off the RF output and follow the laboratory's power, ESD and RF safety procedures before changing connections. Use the board silkscreen labels to locate the correct connectors.

![Four-balun wiring](docs/images/02_wiring.svg)

**Transmitter:**

| From | Through | To |
|---|---|---|
| RFSoC 1 DAC_A (I) | Balun 1 IN → OUT1/OUT2 | Sivers TX I+/I− |
| RFSoC 1 DAC_B (Q) | Balun 2 IN → OUT1/OUT2 | Sivers TX Q+/Q− |

**Receiver:**

| From | Through | To |
|---|---|---|
| Sivers RX I+/I− | Balun 3 OUT1/OUT2 → IN | RFSoC 2 ADC_A (I) |
| Sivers RX Q+/Q− | Balun 4 OUT1/OUT2 → IN | RFSoC 2 ADC_B (Q) |

Wire OUT1 to the positive terminal and OUT2 to the negative terminal on all four baluns. TX DAC_A is tile 2 block 0 (`vout20`); DAC_B is tile 0 block 0 (`vout00`). RX ADC_A is tile 2 block 1 (`vin2_23`); ADC_B is tile 2 block 0 (`vin2_01`).

Connect the common 10 MHz source to a suitable splitter and route one output to the CLK IN port on each RFSoC. Verify the reference input level against the board manual and lab setup. Place the EVKs so their antenna faces point toward the intended link/reflector region. Connect power and the EVK control cables using the vendor procedure.

![Shared clock plan](docs/images/03_clocking.svg)

The final scripts configure the LMK/LMX clock chips and RFDC. The shared 10 MHz reference establishes matched sample-clock frequencies; TX DAC tiles use a common fabric clock and SYSREF-based multi-tile synchronization. Keep the final Path A clock configuration when using the final bitstreams.

## 5. Connect the laptop to both RFSoCs

The demonstrated setup uses two separate network interfaces on one computer. RFSoC 1 connects directly by USB 3.0 in USB-network mode, while RFSoC 2 connects by Ethernet.

| Board | Physical connection | Jupyter address |
|---|---|---|
| RFSoC 1 — TX | USB 3.0 data cable, USB network interface | `http://192.168.3.1:9090` |
| RFSoC 2 — RX | Ethernet cable, dedicated Ethernet interface | `http://192.168.0.198:9090` |

### 5.1 Transmitter: USB

1. Insert the working PYNQ SD card and power on RFSoC 1.
2. Connect its USB networking port to the laptop using a USB data cable.
3. Wait for Windows to recognize the USB network adapter. Open Network Connections (`ncpa.cpl`) to check that it is active.
4. Open [TX Jupyter](http://192.168.3.1:9090) in the browser. The board USB address is `192.168.3.1/24`.
5. If the adapter needs a manual IPv4 address, use an unused address on `192.168.3.0/24` (for example, `192.168.3.2`, mask `255.255.255.0`), with no default gateway for this direct link. Check the actual adapter settings first.

### 5.2 Receiver: Ethernet

1. Insert the working PYNQ SD card and power on RFSoC 2.
2. Connect its Ethernet port directly to the laptop Ethernet port or a USB-to-Ethernet adapter.
3. In Windows, press `Win + R`, enter `ncpa.cpl`, and press Enter.
4. Right-click the Ethernet interface connected to the receiver → Properties → Internet Protocol Version 4 (TCP/IPv4) → Properties.
5. Set the laptop Ethernet address to `192.168.0.50` and subnet mask to `255.255.255.0`. Leave gateway and DNS blank for this direct connection.
6. Open [RX Jupyter](http://192.168.0.198:9090). The receiver uses `192.168.0.198` in the documented bench configuration.

Use only one RFSoC USB-network connection at a time: both boards can use the same default USB IP. The USB and Ethernet links have separate subnets, allowing both Jupyter sessions to remain open simultaneously. If using newly flashed SD cards, configure or confirm the board addresses before proceeding.

The RFSoC Jupyter login password for the lab setup is `xilinx`. If a username is requested, use `xilinx`. These are default lab credentials; use an isolated lab network and change default credentials before exposing the boards to a shared or public network.

If either page fails to load, check the two adapters with `ipconfig` in CMD and test `ping 192.168.3.1` or `ping 192.168.0.198`. Confirm the address and Jupyter port from the board console if necessary.

## 6. Prepare the Jupyter folders

Use the same folder name on each board to simplify file management:

```text
/home/xilinx/jupyter_notebooks/p145b_wideband/
```

Open Jupyter on each board. Use the file browser to create `p145b_wideband`, then upload the following files into the appropriate board's folder. The scripts also search certain legacy folders; the common folder above is supported by both final scripts.

| TX folder | RX folder |
|---|---|
| `p145b_wideband_iq_pl_mod_video_onefclk_plsys.bit` | `p145b_wideband_iq_rx_isac_RD_FINE.bit` |
| `p145b_wideband_iq_pl_mod_video_onefclk_plsys.hwh` | `p145b_wideband_iq_rx_isac_RD_FINE.hwh` |
| `rfsoc1_video_tx_onefclk.py` | `rfsoc2_isac_rd_live.py` |
| `video_link.py` | `video_link.py` |
| | `isac_range.py` |

Keep each `.bit` beside its matching `.hwh`. Use the final known-good files from the lab or release assets when available. Create a Python 3 notebook inside each folder. The run commands in Sections 8 and 9 use `%run` from the folder containing the Python scripts.

## 7. Configure the Sivers front ends

With both EVKs connected to their control computer, open Windows CMD in the extracted release directory. For example:

```cmd
cd /d "C:\path\to\cruijff_evk-Release_20211123_1800"
start_win.cmd -g
```

If Windows reports that the launcher is missing, search the extracted directory for `start_win.cmd` and change into the directory that contains it. The package may have an additional nested release directory. The working package also contains `cruijff_a\pythonGUI\viewNotebook.py`; when the vendor Python environment is configured, the GUI can be launched from that directory using `python viewNotebook.py`.

In the vendor software, identify each EVK, set one as TX and one as RX, and configure both for 28 GHz. Begin with the lab's recorded beam and gain settings and adjust alignment for a strong link. Record the EVK IDs, firmware, beam indices and gain values for future repeatability. The exact GUI control names and gain settings depend on the installed package and should be recorded from the working setup. Enable transmission only after wiring and RF safety checks are complete.

## 8. Start the transmitter

1. Open TX Jupyter at `192.168.3.1:9090`.
2. Open the notebook in the TX `p145b_wideband` directory. Select Kernel → Restart Kernel.
3. Run this in a notebook cell:

```python
%run rfsoc1_video_tx_onefclk.py
```

4. Wait for clock configuration, DAC initialization, DAC tile synchronization and `video TX on`. Confirm the PLL lock indicators. The TX preview displays the predefined image sequence.
5. Leave the transmitter running while starting the receiver.

If the script reports a missing bitstream or module, check the exact filenames and folder in Section 6. The DAC output spectrum should show the expected nominal IF pedestal around 358–896 MHz, with the inner picture tones around 439–815 MHz. Check [laboratory transmit-path procedure](WORKFLOW_LD_EVK_OTA.md) for staged scope measurements and balun tests.

## 9. Start the receiver

1. Clear the sensing area of the test reflector. Keep the antennas and surrounding equipment stationary for background calibration.
2. Open RX Jupyter at `192.168.0.198:9090`; open the RX notebook and restart its kernel.
3. Run:

```python
%run rfsoc2_isac_rd_live.py
```

4. Confirm the loaded RX is RD_FINE, version `0x15AE0009`. The script searches for the final bitstream first and has older RD fallbacks. Check the version before comparing range bins.
5. Wait while the receiver searches carrier offsets, starts acquisition and averages the first 30 RD maps. Proceed when `Background ready` appears.
6. Observe the three panels: decoded image, diagnostic QPSK constellation and RD map. The FPGA generates the image and RD map. The diagnostic constellation, background subtraction, marker selection and plots run in Python.

For a fresh successful image acquisition, look for valid header and checksum indicators (`magic_ok=True`, `hdr_err=0`, `ck_ham=0` where reported) and check that the image counter advances. A retained or soft-decoded image can still be displayed during a later checksum mismatch. Training correlation and QPSK EVM are useful diagnostics, with values depending on the capture and link conditions.

## 10. Verify communication and sensing

![Laboratory reflector setup](docs/images/bench_reflector.jpeg)

1. With the scene empty and background calibration complete, observe the RD map and record a baseline capture.
2. Place a foil-covered reflector in the region illuminated by the antennas. Leave it stationary for at least five successive processed maps.
3. Observe the persistent marker near zero Doppler and the image display. Move the reflector to a second position, then allow the marker to settle.
4. Remove the reflector and check whether the persistent marker clears. Repeat the empty-scene calibration after moving antennas or other major objects.
5. Measure the direct TX–RX separation and both reflector path legs with a ruler. Compare the calculated excess path with the RD map marker.

![Empty scene and foil-covered reflector comparison](docs/images/empty_vs_reflector.png)

### Recorded example captures

![Near reflector capture](docs/images/capture_near_17cm.jpeg)

Near reflector: marker approximately 17 cm, diagnostic EVM 0.36, displayed `ck_ham 3`.

![Far reflector capture](docs/images/capture_far_35cm.jpeg)

Far reflector: marker approximately 35 cm, diagnostic EVM 0.34, displayed `ck_ham 1`.

These supplied captures illustrate stationary sensing with image display. Their nonzero checksum Hamming distances indicate a checksum mismatch for the reported acquisitions; use fresh checksum-matching acquisitions to validate communication integrity.

![Bistatic sensing geometry](docs/images/08_bistatic.svg)

Excess path is `TX→object + object→RX − TX→RX`, using the direct path as the reference. At the final 1.72032 GS/s sample rate, one delay bin is approximately 17.4 cm. The 537.6 MHz nominal occupied bandwidth gives a theoretical excess-path resolution of approximately 55.8 cm. The 17 cm and 35 cm markers are one and two delay bins from the reference. Doppler spacing is approximately 84 kHz, consistent with the project's stationary-object demonstration.

Read [range-Doppler sensing](docs/12_RANGE_DOPPLER.md) and [validation](docs/16_VALIDATION_AND_FUTURE_WORK.md) for the measured geometry examples and acceptance tests.

## 11. Understand the implementation

### Final waveform parameters

| Parameter | Value |
|---|---:|
| RF | 28 GHz |
| External reference | 10 MHz |
| RFDC reference | 491.52 MHz |
| ADC/DAC sample rate | 3.44064 GS/s |
| Digital complex sample rate | 1.72032 GS/s |
| Stream parallelism | 8 samples/beat, nominal 215.04 MHz |
| Digital IF | 627.23 MHz |
| FFT / cyclic prefix | 2048 / 512 samples |
| Used subcarriers | 640 |
| Subcarrier spacing | 840 kHz |
| Nominal occupied bandwidth | 537.6 MHz |
| Frame | 1 training + 7 data symbols, 20,480 samples |
| Data-symbol allocation | 392 payload positions, 80 pilots, 168 fixed fill |
| Pilot | 1+j0, every eighth used tone |
| Image | 64×36 pixels, four gray levels, 2 bits/pixel |
| Repetitions | 8192 frames per image, eight predefined images |
| RD map | 8×2048, zero delay column 1024, zero Doppler row 4 |

![OFDM frame structure](docs/images/04_frame.svg)

The 2048-point transform gives 840 kHz tone spacing at the final sample rate. The 640 occupied tones provide the intended bandwidth while limiting the occupied grid. The inner payload tones sit above the balun's 400 MHz lower cutoff after digital translation. Each picture includes 4608 pixel bits, a 48-bit header and 832 padding bits across 5488 payload-position bits. The configured unique picture rate is about 10.25 images/s (47.3 kb/s of pixel payload); measure successful receiver throughput separately.

### Transmitter

![TX processing](docs/images/05_tx.svg)

`video_link.py` defines the payload and grid; the ROM generators prepare the frequency-domain values. `pl_ofdm_mod_video.v` builds each time-domain frame using the IFFT, cyclic prefix, complex mixing and scaling, then repeats each frame. `ssr_iq_split.v` drives the DAC I and Q paths. The TX Python script programs the clock chips and RFDC, synchronizes the two DAC tiles and starts playback.

### Receiver

![RX processing](docs/images/06_rx.svg)

`iq_capture_core.v` captures paired I/Q beats. `pl_ofdm_isac_rd_fine.v` performs digital mixing, timing and training synchronization, FFT, channel estimation, and the communication and sensing processing. The communication branch averages 16 neighboring channel estimates, applies conjugate-based equalization and pilot phase correction, slices QPSK bits and checks the XOR checksum. The sensing branch uses raw training and pilot observations, nearest-pilot fill, an eight-point Doppler DFT, a 2048-point range IFFT and power calculation.

### PL and PS interface

![AXI interface](docs/images/07_axi.svg)

The PS triggers acquisition using AXI-Lite registers, polls status and reads the image and RD map from memory-mapped PL memory. The diagnostic ADC capture uses a separate AXI DMA path. The final RD map starts at offset `0x8000`; the image starts at `0x2000` and soft image at `0x3000`. The full register and memory definitions are documented in [PL–PS interface](docs/10_PL_PS_INTERFACE.md) and in the receiver HDL header.

## 12. Modify and rebuild the design

Start from the known-good release. For a new image or waveform, change the payload/grid definition and regenerate its ROM files. For signal processing changes, edit the corresponding HDL and rebuild. For detector thresholds or display changes, edit the Python script; those changes can be tested using the existing overlay.

| Change | File |
|---|---|
| Image content, header, modulation or grid | `notebooks/video_link.py` and matching HDL |
| Waveform ROM generation | `hdl/gen_tx_grid.py`, `hdl/gen_tx_video.py` |
| TX playback and repetitions | `hdl/pl_ofdm_mod_video.v`, TX Python constants |
| RX synchronization, estimation, equalization, sensing | `hdl/pl_ofdm_isac_rd_fine.v` |
| Range and Doppler units | `notebooks/isac_range.py` |
| Background, persistence and thresholds | `notebooks/rfsoc2_isac_rd_live.py` |
| FPGA wiring, IP and clocks | `tcl/` and `constraints/` |

### Generate ROMs on the build PC

From the repository root in the Python environment created earlier:

```cmd
python hdl/gen_tx_grid.py
python hdl/gen_tx_video.py
```

Verify that `artifacts/` contains `tx_grid_re.mem`, `tx_grid_im.mem`, `cos_q15_1024.mem`, `tx_video_re.mem` and `tx_video_im.mem`. The video generator checks the training symbol against the reference grid.

### Build with Vivado 2024.1

The TX Tcl requires the original `vivado_rfsoc4x2/vivado_rfsoc4x2.xpr` project and its sources. Obtain that project first. Update `p145b_root` in the TX Tcl and the RFSoC board-file directory in the RX Tcl to match the local PC. Back up the original Vivado project. Open Vivado with no other active project, set the Tcl console working directory to the repository root, then run:

```tcl
source tcl/build_iq_pl_mod_video_onefclk_plsys.tcl
```

Close the project and use a separate clean session for RX:

```tcl
source tcl/build_iq_rx_isac_rd_fine.tcl
```

Check synthesis and implementation, timing, CDC and DRC reports; verify the generated `.bit` and matching `.hwh`. Upload the newly built pairs to the appropriate boards and repeat Sections 8–10. The clean-build procedure remains an acceptance test for the handover. See [building bitstreams](docs/13_BUILDING_BITSTREAMS.md) for prerequisites and details.

## 13. Troubleshoot and shut down

| Symptom | Check first |
|---|---|
| Jupyter unavailable | TX USB vs RX Ethernet, addresses, network adapter and boot status |
| EVK launcher unavailable | Extract complete vendor package and locate `start_win.cmd` |
| Bitstream or HWH error | Exact matching final files in the board folder |
| PLL lock failure | Shared reference, reference input level and final clock tables |
| Weak training correlation | TX running, EVK modes, beams, cables, DAC spectrum |
| Image corruption or checksum mismatch | I/Q polarity, timing skew, MTS, carrier offset, channel estimate |
| Wrong range scale | Receiver version, sample rate, stride and zero-delay reference |
| Unstable sensing marker | Clear scene, recalibrate background, check reflector placement and threshold |
| Vivado build failure | Original TX project, generated ROMs, board-file path and build logs |

Use `rfsoc2_video_error_map_cell.py` and `rfsoc2_skew_score_cell.py` for I/Q debugging. The common TX clock and DAC multi-tile synchronization address the earlier I/Q timing problem. Follow the [troubleshooting guide](docs/15_TROUBLESHOOTING.md) for staged checks.

To finish a test, disable TX RF using the vendor GUI and the lab-approved TX mute procedure. The TX FPGA continues waveform playback after the preview cell is interrupted, so explicitly mute/disable RF before disconnecting cables. Shut down the boards using the lab's normal procedure.

## 14. Documentation and research continuation

| Chapter | Subject |
|---|---|
| [01](docs/01_START_HERE.md) | Project overview and learning path |
| [02](docs/02_FUNDAMENTALS.md) | Engineering fundamentals |
| [03](docs/03_HARDWARE_SETUP.md) | Hardware, cabling and laptop connections |
| [04](docs/04_SOFTWARE_INSTALLATION.md) | Software and networking setup |
| [05](docs/05_CLOCK_CONFIGURATION.md) | Clocking and IF selection |
| [06](docs/06_RUNNING_THE_DEMO.md) | Demonstration procedure |
| [07](docs/07_SIGNAL_STRUCTURE.md) | Waveform and image format |
| [08](docs/08_TRANSMITTER.md) | TX implementation |
| [09](docs/09_RECEIVER.md) | RX implementation |
| [10](docs/10_PL_PS_INTERFACE.md) | AXI-Lite, DMA and registers |
| [11](docs/11_CHANNEL_ESTIMATION.md) | Channel estimation and equalization |
| [12](docs/12_RANGE_DOPPLER.md) | Sensing, resolution and detector settings |
| [13](docs/13_BUILDING_BITSTREAMS.md) | ROM and Vivado builds |
| [14](docs/14_CODE_REFERENCE.md) | Source-file navigation |
| [15](docs/15_TROUBLESHOOTING.md) | Debugging and verification |
| [16](docs/16_VALIDATION_AND_FUTURE_WORK.md) | Recorded measurements and research directions |

Additional existing references: [laboratory procedure](WORKFLOW_LD_EVK_OTA.md), [simultaneous ISAC](docs/ISAC_SIMULTANEOUS.md), [external clock configuration](notebooks/RFSOC_EXT_REF_CLOCK.md), [project poster](P145b_ISAC_Poster.pdf).

Future research includes improving communication reliability, adding dynamic payloads, processing coherent multiple frames for finer Doppler, measuring BER and sensing detection performance, adaptive beam selection, and implementing physical-layer signal authentication and integrity protection. Record each change against a known-good hardware and software configuration.
