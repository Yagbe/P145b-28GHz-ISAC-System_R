# 05 — Clock configuration

![Clock plan](images/03_clocking.svg)

Final Path A uses 10 MHz external reference, LMX output 491.52 MHz, DAC/ADC sample rate 3440.64 MS/s and digital complex sample rate 1720.32 MS/s (factor of two). Eight samples per beat give 215.04 MHz nominal sample-stream clock. The TX I/Q streams share `clk_dac2`; multi-tile synchronization aligns DAC tiles 2 and 0 using PL SYSREF.

The shared reference matches the sample-clock frequencies. The final scripts program the clocks; RF carrier phase and residual offset are handled by receiver processing. Confirm PLL lock LEDs and `RATE=0xffffffff` in a stable Path A capture. The earlier sensing-only configuration uses a 384 MHz LMX reference and 3.84 GS/s converter rate.

Why the IF shift? The baluns begin around 400 MHz; zero-IF occupancy would mostly lie below this. The digital mixer translates the nominal band to about 358–896 MHz, with picture tones about 439–815 MHz. RFDC NCO stays at zero. The low edge tones can still be attenuated.

Source: `notebooks/RFSOC_EXT_REF_CLOCK.md` and final TX/RX scripts.
