# 01 — Start here: understand ISAC

![System architecture](images/01_system.svg)

P145b sends images wirelessly and senses stationary reflectors using the same OFDM waveform. The two RFSoC 4×2 boards provide digital processing and data conversion; the Sivers front ends translate analog I/Q to and from 28 GHz. This is a bistatic system: transmitter and receiver are physically separate.

**Learning path:** read 02 for terms, 03–06 to operate the system, 07–12 to change the implementation, 13–15 to rebuild, debug and validate, and 16 for research directions.

**Before starting:** collect the two final bitstream pairs and the working board images. The [README](../README.md) contains the complete setup procedure; [release prerequisites](../MISSING_FILES.md) lists the remaining handover dependencies.
