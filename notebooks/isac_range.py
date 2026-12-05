"""Range and Doppler axis helpers for the video / ISAC receivers.

Video Path A uses converter Fs = 3440.64 MS/s with x2 interpolation, so the
OFDM (complex) sample rate is 1720.32 MS/s. Delay profiles from pl_ofdm_isac_rx
are 512 bins with bin 256 at the FFT-window start (zero excess delay).

This module only does unit conversion for plots. It does not sense or decode.
"""
from __future__ import annotations

import numpy as np

C_M_S = 299_792_458.0
# Path A video OFDM sample rate.
FS_OFDM_HZ = 1720.32e6
BANDWIDTH_HZ = 537.6e6  # 640 used bins * (FS_OFDM_HZ / 2048) = 640 * 840 kHz
RF_HZ = 28e9
DELAY_ZERO_BIN = 256
N_DELAY = 512
N_DOPPLER = 8
DOPPLER_ZERO_ROW = 4
SPS = 2560  # CP 512 + NFFT 2048
# 1D delay profile steps one OFDM sample per bin.
# The 8x512 range-Doppler map stores every 4th IFFT sample (same packing as
# pl_ofdm_sense). Bin 256 is still zero delay.
PROFILE_STRIDE = 1
RD_STRIDE = 4


def delay_bin_to_tau_s(bin_index, zero_bin=DELAY_ZERO_BIN, fs_hz=FS_OFDM_HZ, stride=PROFILE_STRIDE):
    return (float(bin_index) - float(zero_bin)) * float(stride) / float(fs_hz)


def excess_bistatic_cm(bin_index, zero_bin=DELAY_ZERO_BIN, fs_hz=FS_OFDM_HZ, stride=PROFILE_STRIDE):
    """Excess path length Delta_L = c * tau, in centimeters."""
    return 100.0 * C_M_S * delay_bin_to_tau_s(bin_index, zero_bin, fs_hz, stride)


def mono_equivalent_cm(bin_index, zero_bin=DELAY_ZERO_BIN, fs_hz=FS_OFDM_HZ, stride=PROFILE_STRIDE):
    """Monostatic-equivalent range R = c * tau / 2, in centimeters.

    The TX and RX antennas are separate, so this is only an approximation of
    target distance unless the antenna geometry is accounted for.
    """
    return 0.5 * excess_bistatic_cm(bin_index, zero_bin, fs_hz, stride)


def delay_axis_cm(n_bins=N_DELAY, zero_bin=DELAY_ZERO_BIN, fs_hz=FS_OFDM_HZ, monostatic=False, stride=PROFILE_STRIDE):
    bins = np.arange(n_bins, dtype=np.float64)
    if monostatic:
        return np.array([mono_equivalent_cm(b, zero_bin, fs_hz, stride) for b in bins])
    return np.array([excess_bistatic_cm(b, zero_bin, fs_hz, stride) for b in bins])


def bin_spacing_cm(fs_hz=FS_OFDM_HZ, monostatic=False, stride=PROFILE_STRIDE):
    """Spacing between adjacent delay bins, in centimeters."""
    step = 100.0 * C_M_S * float(stride) / float(fs_hz)
    return 0.5 * step if monostatic else step


def range_resolution_cm(bandwidth_hz=BANDWIDTH_HZ, monostatic=True):
    """Ideal range resolution from occupied bandwidth (not bin spacing)."""
    if monostatic:
        return 100.0 * C_M_S / (2.0 * float(bandwidth_hz))
    return 100.0 * C_M_S / float(bandwidth_hz)


def resolution_notes(fs_hz=FS_OFDM_HZ, bandwidth_hz=BANDWIDTH_HZ):
    return {
        "fs_ofdm_hz": float(fs_hz),
        "bandwidth_hz": float(bandwidth_hz),
        "bin_spacing_bistatic_cm": bin_spacing_cm(fs_hz, monostatic=False),
        "bin_spacing_mono_cm": bin_spacing_cm(fs_hz, monostatic=True),
        "resolution_bistatic_cm": range_resolution_cm(bandwidth_hz, monostatic=False),
        "resolution_mono_cm": range_resolution_cm(bandwidth_hz, monostatic=True),
        "zero_bin": DELAY_ZERO_BIN,
    }


def doppler_axis_hz(n_row=N_DOPPLER, zero_row=DOPPLER_ZERO_ROW, fs_hz=FS_OFDM_HZ, sps=SPS):
    """Doppler frequency for each row. Row `zero_row` is 0 Hz."""
    t_cpi = n_row * sps / float(fs_hz)
    return (np.arange(n_row, dtype=np.float64) - float(zero_row)) / t_cpi


def doppler_bin_hz(row, n_row=N_DOPPLER, zero_row=DOPPLER_ZERO_ROW, fs_hz=FS_OFDM_HZ, sps=SPS):
    return float(doppler_axis_hz(n_row, zero_row, fs_hz, sps)[int(row)])


def mono_radial_velocity_mps(fd_hz, rf_hz=RF_HZ):
    """Monostatic-equivalent radial speed v = lambda * fd / 2."""
    lam = C_M_S / float(rf_hz)
    return lam * float(fd_hz) / 2.0


def peak_readout(bin_index, power=None, fs_hz=FS_OFDM_HZ):
    b = int(bin_index)
    return {
        "bin": b,
        "tau_ns": 1e9 * delay_bin_to_tau_s(b, fs_hz=fs_hz),
        "excess_bistatic_cm": excess_bistatic_cm(b, fs_hz=fs_hz),
        "mono_equivalent_cm": mono_equivalent_cm(b, fs_hz=fs_hz),
        "power": None if power is None else float(power),
    }
