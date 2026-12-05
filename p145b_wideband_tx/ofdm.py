"""SSR OFDM frame generator for spectrum-path-A playback."""

from __future__ import annotations

import json
from pathlib import Path

import numpy as np

from .numerology import NUMEROLOGY, WidebandTxNumerology

# RFDC PG269-style packing: sample k uses 32 bits, I in [15:0], Q in [31:16],
# earliest sample in the LSBs of the 256-bit beat.
QPSK = np.array(
    [1 + 1j, 1 - 1j, -1 + 1j, -1 - 1j],
    dtype=np.complex128,
) / np.sqrt(2)


def used_bins(n: WidebandTxNumerology = NUMEROLOGY) -> np.ndarray:
    """Natural-order FFT bins: +1..+N/2 and -N/2..-1, DC and guards null."""
    half = n.n_used // 2
    pos = np.arange(1, half + 1, dtype=np.int64)
    neg = np.arange(n.n_fft - half, n.n_fft, dtype=np.int64)
    return np.concatenate([neg, pos])


def pilot_mask(bins: np.ndarray, every: int = 8) -> np.ndarray:
    mask = np.zeros(len(bins), dtype=bool)
    mask[::every] = True
    return mask


def qpsk_from_bits(bits: np.ndarray) -> np.ndarray:
    idx = bits[0::2] * 2 + bits[1::2]
    return QPSK[idx]


def build_grid(
    rng: np.random.Generator,
    n: WidebandTxNumerology,
    training: bool,
) -> tuple[np.ndarray, np.ndarray]:
    bins = used_bins(n)
    grid = np.zeros(n.n_fft, dtype=np.complex128)
    n_bins = len(bins)
    bits = rng.integers(0, 2, size=2 * n_bins, dtype=np.int64)
    symbols = qpsk_from_bits(bits)
    pilots = pilot_mask(bins)
    if not training:
        # Data symbols: known BPSK pilots, random QPSK data.
        symbols[pilots] = 1.0 + 0.0j
    grid[bins] = symbols
    return grid, symbols


def ofdm_symbol(grid: np.ndarray, n: WidebandTxNumerology) -> np.ndarray:
    time = np.fft.ifft(grid, n=n.n_fft)
    return np.concatenate([time[-n.cp_len :], time])


def generate_frame(
    seed: int = 0,
    n: WidebandTxNumerology = NUMEROLOGY,
) -> dict:
    rng = np.random.default_rng(seed)
    iq = np.empty(n.n_samples, dtype=np.complex128)
    x_known = np.zeros((n.n_symbols, n.n_fft), dtype=np.complex128)
    cursor = 0
    for m in range(n.n_symbols):
        training = m < n.n_train_symbols
        grid, _ = build_grid(rng, n, training=training)
        x_known[m] = grid
        sym = ofdm_symbol(grid, n)
        iq[cursor : cursor + n.samples_per_symbol] = sym
        cursor += n.samples_per_symbol

    if n.if_shift_hz:
        t = np.arange(iq.size, dtype=np.float64) / n.fs_ofdm
        iq = iq * np.exp(1j * 2.0 * np.pi * n.if_shift_hz * t)

    peak = np.max(np.abs(iq))
    iq = iq / peak * n.qpsk_scale
    i16 = np.empty(iq.size * 2, dtype=np.int16)
    i16[0::2] = np.clip(np.round(iq.real * 32767), -32767, 32767).astype(np.int16)
    i16[1::2] = np.clip(np.round(iq.imag * 32767), -32767, 32767).astype(np.int16)
    return {
        "iq": iq,
        "int16_iq": i16,
        "x_known": x_known,
        "used_bins": used_bins(n),
        "numerology": n,
    }


def pack_ssr_beats(int16_iq: np.ndarray, ssr: int) -> np.ndarray:
    """Pack interleaved int16 I/Q into little-endian 256-bit AXIS beats."""
    n_samp = int16_iq.size // 2
    if n_samp % ssr:
        raise ValueError("Sample count must be a multiple of SSR")
    samples = int16_iq.reshape(n_samp, 2)  # I, Q
    beats = samples.reshape(-1, ssr, 2)
    return np.ascontiguousarray(beats).view(np.uint8).reshape(-1, ssr * 4)


def occupied_bandwidth_hz(iq: np.ndarray, fs: float, power_frac: float = 0.99) -> float:
    spec = np.fft.fftshift(np.fft.fft(iq, n=int(2 ** np.ceil(np.log2(iq.size * 4)))))
    p = np.abs(spec) ** 2
    p /= p.sum()
    c = np.cumsum(p)
    lo = np.searchsorted(c, (1 - power_frac) / 2)
    hi = np.searchsorted(c, 1 - (1 - power_frac) / 2)
    freqs = np.fft.fftshift(np.fft.fftfreq(spec.size, d=1 / fs))
    return float(freqs[min(hi, len(freqs) - 1)] - freqs[lo])


def used_span_hz(n: WidebandTxNumerology = NUMEROLOGY) -> float:
    return n.occupied_bw


def write_mem_hex(beats: np.ndarray, path: Path) -> None:
    """One 256-bit word per line, MSByte first, for $readmemh."""
    lines = []
    for beat in beats:
        # beat bytes are little-endian, TDATA[7:0] first
        lines.append(beat[::-1].tobytes().hex())
    path.write_text("\n".join(lines) + "\n", encoding="ascii")


def export_artifacts(out_dir: Path, seed: int = 0, n: WidebandTxNumerology = NUMEROLOGY) -> dict:
    out_dir.mkdir(parents=True, exist_ok=True)
    frame = generate_frame(seed=seed, n=n)
    beats = pack_ssr_beats(frame["int16_iq"], n.ssr)
    b99 = occupied_bandwidth_hz(frame["iq"], n.fs_ofdm)
    np.save(out_dir / "iq_complex64.npy", frame["iq"].astype(np.complex64))
    np.save(out_dir / "x_known.npy", frame["x_known"].astype(np.complex64))
    np.save(out_dir / "used_bins.npy", frame["used_bins"])
    frame["int16_iq"].tofile(out_dir / "iq_int16.bin")
    beats.tofile(out_dir / "ssr_axis_beats.bin")
    write_mem_hex(beats, out_dir / "ssr_axis_beats.mem")

    meta = {
        "fs_ofdm": n.fs_ofdm,
        "n_fft": n.n_fft,
        "n_used": n.n_used,
        "delta_f_hz": n.delta_f,
        "cp_len": n.cp_len,
        "ssr": n.ssr,
        "fabric_hz": n.fabric_hz,
        "rfdc_interpolation": n.rfdc_interpolation,
        "rfdc_analog_hz": n.rfdc_analog_hz,
        "nco_hz": n.nco_hz,
        "occupied_bw_design_hz": n.occupied_bw,
        "occupied_bw_99pct_hz": b99,
        "if_lower_hz": n.if_lower_hz,
        "if_upper_hz": n.if_upper_hz,
        "n_samples": n.n_samples,
        "n_beats": n.n_beats,
        "axis_width_bits": n.axis_width_bits,
        "seed": seed,
        "analog_plan": "C2R_single_DAC_vout20",
        "mixer_mode": "MIXER_MODE_C2R",
        "baseline_untouched": "rfsoc_ofdm ofdm_tx_v0_5 / ofdm_rx_v0_5",
    }
    (out_dir / "params.json").write_text(json.dumps(meta, indent=2), encoding="utf-8")
    if b99 < 1e9 and n.occupied_bw < 1e9:
        raise RuntimeError("Generated waveform is not >1 GHz")
    return meta


def real_slab_edges_hz(x: np.ndarray, fs: float, db: float = -20.0) -> tuple[float, float]:
    """Positive-frequency edges of a real waveform at `db` below the in-band peak."""
    spec = np.fft.rfft(x, n=int(2 ** np.ceil(np.log2(x.size * 4))))
    p = np.abs(spec) ** 2
    freqs = np.fft.rfftfreq(int(2 ** np.ceil(np.log2(x.size * 4))), d=1 / fs)
    peak = p.max()
    thresh = peak * 10 ** (db / 10.0)
    above = np.where(p >= thresh)[0]
    if above.size == 0:
        raise RuntimeError("No spectral occupancy found")
    return float(freqs[above[0]]), float(freqs[above[-1]])


def export_iq_shift_artifacts(out_dir: Path, seed: int = 0) -> dict:
    """Write the complex-mixed (low-IF) OFDM frame for the LD + EVK02001 I/Q path."""
    from .numerology import IQ_SHIFT

    n = IQ_SHIFT
    out_dir.mkdir(parents=True, exist_ok=True)
    frame = generate_frame(seed=seed, n=n)
    beats = pack_ssr_beats(frame["int16_iq"], n.ssr)
    i_lo, i_hi = real_slab_edges_hz(frame["iq"].real, n.fs_ofdm)
    q_lo, q_hi = real_slab_edges_hz(frame["iq"].imag, n.fs_ofdm)
    def _ok(lo, hi, name):
        if lo < 350e6 or lo > 430e6 or hi < 940e6 or hi > 1100e6:
            raise RuntimeError(
                f"{name} slab {lo/1e6:.1f}–{hi/1e6:.1f} MHz is not ~400–1000 MHz"
            )

    _ok(i_lo, i_hi, "I")
    _ok(q_lo, q_hi, "Q")

    np.save(out_dir / "iq_shift_complex64.npy", frame["iq"].astype(np.complex64))
    write_mem_hex(beats, out_dir / "ssr_axis_iq_shift.mem")
    beats.tofile(out_dir / "ssr_axis_iq_shift.bin")

    meta = {
        "fs_ofdm": n.fs_ofdm,
        "n_fft": n.n_fft,
        "n_used": n.n_used,
        "delta_f_hz": n.delta_f,
        "if_shift_hz": n.if_shift_hz,
        "occupied_bw_design_hz": n.occupied_bw,
        "analog_lo_hz": n.analog_lo_hz,
        "analog_hi_hz": n.analog_hi_hz,
        "i_minus20db_hz": (i_lo, i_hi),
        "q_minus20db_hz": (q_lo, q_hi),
        "n_beats": n.n_beats,
        "seed": seed,
        "analog_plan": "complex_low_IF_I_Q_C2R_NCO0",
        "mem_file": "ssr_axis_iq_shift.mem",
        "do_not_overwrite": ["ssr_axis_beats.mem", "p145b_wideband_tx.bit", "p145b_wideband_iq.bit"],
    }
    (out_dir / "iq_shift_params.json").write_text(json.dumps(meta, indent=2), encoding="utf-8")
    return meta
