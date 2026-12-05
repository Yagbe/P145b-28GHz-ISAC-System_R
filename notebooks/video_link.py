"""Picture payload and receiver decode for the constant-frame OFDM link.

Every transmitted frame keeps the same length, cyclic prefix, training symbol,
and pilots. The seven data symbols carry one picture. Eight pictures repeat
forever. The receiver hard-slices those symbols and plays the pictures back.

Symbol 0 is the same QPSK training grid as the sensing waveform (seed 0).
"""
from __future__ import annotations

import numpy as np

NFFT = 2048
CP = 512
SPS = NFFT + CP
FRAME = 8 * SPS
NUSED = 640
N_FRAMES = 8
WIDTH = 64
HEIGHT = 36
MAGIC = 0xA55A
HEADER_BITS = 48
# FIF/FS_TX is the mixer phase step, the same step as MIX_INC in the HDL.
# It is 700.03125 MHz at 1.92 GS/s and 627.23 MHz at 1720.32 MS/s.
FIF = 700031250.0
FS_TX = 1.92e9
QPSK = np.array([1 + 1j, 1 - 1j, -1 + 1j, -1 - 1j], dtype=np.complex128) / np.sqrt(2)

# 5x7 letters and 3x5 digits. '1' is ink.
FONT = {
    "I": ("11111", "00100", "00100", "00100", "00100", "00100", "11111"),
    "S": ("01111", "10000", "10000", "01110", "00001", "00001", "11110"),
    "A": ("01110", "10001", "10001", "11111", "10001", "10001", "10001"),
    "C": ("01110", "10001", "10000", "10000", "10000", "10001", "01110"),
}
DIGIT = {
    0: ("111", "101", "101", "101", "111"),
    1: ("010", "110", "010", "010", "111"),
    2: ("111", "001", "111", "100", "111"),
    3: ("111", "001", "111", "001", "111"),
    4: ("101", "101", "111", "001", "001"),
    5: ("111", "100", "111", "001", "111"),
    6: ("111", "100", "111", "101", "111"),
    7: ("111", "001", "001", "001", "001"),
}


def used_bins():
    half = NUSED // 2
    return np.concatenate([
        np.arange(NFFT - half, NFFT, dtype=np.int64),
        np.arange(1, half + 1, dtype=np.int64),
    ])


BINS = used_bins()
PILOTS = np.zeros(NUSED, dtype=bool)
PILOTS[::8] = True
DATA = ~PILOTS
# The sample-clock stretch smears the band-edge bins, so the picture only uses
# the inner data bins. Edge bins carry a fixed QPSK fill.
GUARD = 96
_INDEX = np.arange(NUSED)
INNER = DATA & (_INDEX >= GUARD) & (_INDEX < NUSED - GUARD)
N_DATA = int(np.count_nonzero(INNER))
PAYLOAD_BITS = N_DATA * 2 * 7
_EDGE = DATA & ~INNER
_edge_rng = np.random.default_rng(1)
_edge_bits = _edge_rng.integers(0, 2, size=2 * int(np.count_nonzero(_EDGE)))
EDGE_SYMS = QPSK[_edge_bits[0::2] * 2 + _edge_bits[1::2]]


def _training_grid():
    rng = np.random.default_rng(0)
    bits = rng.integers(0, 2, size=2 * NUSED)
    syms = QPSK[bits[0::2] * 2 + bits[1::2]]
    grid = np.zeros(NFFT, dtype=np.complex128)
    grid[BINS] = syms
    return grid


TRAIN = _training_grid()


def _stamp(img, glyph, x0, y0, scale, level):
    for y, row in enumerate(glyph):
        for x, ch in enumerate(row):
            if ch != "1":
                continue
            img[y0 + y * scale:y0 + (y + 1) * scale,
                x0 + x * scale:x0 + (x + 1) * scale] = level


def render_frame(index):
    """One picture, gray levels 0..3. The bright block steps to the right."""
    img = np.ones((HEIGHT, WIDTH), dtype=np.uint8)
    x = 2 + int(index) * 6
    img[1:8, x:x + 6] = 3
    if index:
        img[1:8, 2:x] = 2
    _stamp(img, FONT["I"], 4, 12, 2, 3)
    _stamp(img, FONT["S"], 16, 12, 2, 3)
    _stamp(img, FONT["A"], 28, 12, 2, 3)
    _stamp(img, FONT["C"], 40, 12, 2, 3)
    _stamp(img, DIGIT[int(index) % 8], 54, 26, 2, 3)
    return img


def _push(buf, value, nbits):
    for shift in range(nbits - 1, -1, -1):
        buf.append((int(value) >> shift) & 1)


def _checksum(pix_bits):
    acc = 0
    word = 0
    count = 0
    for bit in pix_bits:
        word = ((word << 1) | int(bit)) & 0xFFFF
        count += 1
        if count == 16:
            acc ^= word
            word = 0
            count = 0
    if count:
        acc ^= word
    return acc & 0xFFFF


def pack_payload(index):
    """Data-symbol bits: magic, frame number, frame count, checksum, pixels."""
    img = render_frame(index)
    pix_bits = []
    for pix in img.reshape(-1):
        _push(pix_bits, int(pix) & 0x3, 2)
    if PAYLOAD_BITS < HEADER_BITS + len(pix_bits):
        raise RuntimeError("picture does not fit in one OFDM frame")
    bits = []
    _push(bits, MAGIC, 16)
    _push(bits, int(index) & 0xFF, 8)
    _push(bits, N_FRAMES, 8)
    _push(bits, _checksum(pix_bits), 16)
    bits.extend(pix_bits)
    bits.extend([0] * (PAYLOAD_BITS - len(bits)))
    return np.asarray(bits, dtype=np.uint8)


def _take(bits, nbits, cursor):
    value = 0
    for _ in range(nbits):
        value = (value << 1) | int(bits[cursor])
        cursor += 1
    return value, cursor


def unpack_payload(bits, require_checksum=True):
    """Return (frame index, image, checksum_ok) when the header matches, else None.

    With require_checksum=False, frames with a bad checksum are still returned
    since a few flipped bits usually leave the picture readable.
    """
    if len(bits) < PAYLOAD_BITS:
        return None
    magic, cursor = _take(bits, 16, 0)
    index, cursor = _take(bits, 8, cursor)
    count, cursor = _take(bits, 8, cursor)
    check, cursor = _take(bits, 16, cursor)
    if magic != MAGIC or count != N_FRAMES or index >= N_FRAMES:
        return None
    img = np.zeros(WIDTH * HEIGHT, dtype=np.uint8)
    pix_bits = []
    for i in range(img.size):
        pix, cursor = _take(bits, 2, cursor)
        img[i] = pix
        _push(pix_bits, pix, 2)
    checksum_ok = check == _checksum(pix_bits)
    if require_checksum and not checksum_ok:
        return None
    return int(index), img.reshape(HEIGHT, WIDTH), checksum_ok


def video_grids():
    """Eight frames. Row 0 of every frame is the shared training symbol."""
    grids = np.zeros((N_FRAMES, 8, NFFT), dtype=np.complex128)
    for frame in range(N_FRAMES):
        grids[frame, 0] = TRAIN
        bits = pack_payload(frame)
        cursor = 0
        for sym in range(1, 8):
            edge_i = 0
            values = np.empty(NUSED, dtype=np.complex128)
            for i in range(NUSED):
                if PILOTS[i]:
                    values[i] = 1.0 + 0.0j
                elif INNER[i]:
                    b0 = int(bits[cursor])
                    b1 = int(bits[cursor + 1])
                    cursor += 2
                    values[i] = QPSK[b0 * 2 + b1]
                else:
                    values[i] = EDGE_SYMS[edge_i]
                    edge_i += 1
            grids[frame, sym, BINS] = values
        if cursor != PAYLOAD_BITS:
            raise RuntimeError("bit cursor stopped at %s" % cursor)
    return grids


def q15_pair(grid):
    re = np.clip(np.rint(np.real(grid) * 32767.0), -32768, 32767).astype(np.int32)
    im = np.clip(np.rint(np.imag(grid) * 32767.0), -32768, 32767).astype(np.int32)
    return re, im


def _body(wave, start, sym):
    i0 = start + sym * SPS + CP
    return wave[i0:i0 + NFFT]


def demod_at(wave, start, require_checksum=False):
    """Equalize one aligned baseband frame and slice the data symbols."""
    if start < 0 or start + FRAME > wave.size:
        return None
    y0 = np.fft.fft(_body(wave, start, 0))
    h = y0[BINS] / TRAIN[BINS]
    bits = np.zeros(PAYLOAD_BITS, dtype=np.uint8)
    cursor = 0
    pts = []
    for sym in range(1, 8):
        spec = np.fft.fft(_body(wave, start, sym))
        eq = spec[BINS] * np.conj(h) / (np.abs(h) ** 2 + 1e-18)
        ref = np.sum(eq[PILOTS])
        if abs(ref) > 0:
            eq = eq * np.exp(-1j * np.angle(ref))
        data = eq[INNER]
        b0 = (np.real(data) < 0).astype(np.uint8)
        b1 = (np.imag(data) < 0).astype(np.uint8)
        pair = np.empty(b0.size * 2, dtype=np.uint8)
        pair[0::2] = b0
        pair[1::2] = b1
        bits[cursor:cursor + pair.size] = pair
        cursor += pair.size
        pts.append(data)
    cloud = np.concatenate(pts)
    ideal = QPSK[(np.real(cloud) < 0).astype(np.int64) * 2 + (np.imag(cloud) < 0).astype(np.int64)]
    evm = float(np.sqrt(np.mean(np.abs(cloud - ideal) ** 2) / (np.mean(np.abs(ideal) ** 2) + 1e-18)))
    unpacked = unpack_payload(bits, require_checksum=require_checksum)
    if unpacked is None:
        return None
    index, image, checksum_ok = unpacked
    return {
        "index": index,
        "image": image,
        "evm": evm,
        "cloud": cloud,
        "checksum_ok": checksum_ok,
    }


def _ofdm_frame(grid):
    parts = []
    for sym in range(8):
        body = np.fft.ifft(grid[sym])
        parts.append(body[-CP:])
        parts.append(body)
    return np.concatenate(parts)


def _interp(z, pos):
    """Windowed-sinc interpolation of z at fractional indexes."""
    half = 24
    i0 = np.floor(pos).astype(np.int32)
    out = np.zeros(pos.size, dtype=np.complex128)
    win = np.hamming(2 * half)
    for tap in range(-half + 1, half):
        j = i0 + tap
        valid = (j >= 0) & (j < z.size)
        weight = np.sinc(pos - j) * win[tap + half - 1]
        out[valid] += z[j[valid]] * weight[valid]
    return out


TX_MIX = 1565943398


def _sense_mix(ii, qq, period, sign=+1.0):
    """Same NCO as pl_ofdm_sense: mix_inc = TX_MIX * FRAME / period."""
    z = ii.astype(np.float64) + 1j * qq.astype(np.float64)
    z = z - np.mean(z)
    mix_inc = int(round(TX_MIX * FRAME / float(period))) & 0xFFFFFFFF
    n = np.arange(z.size, dtype=np.float64)
    return z * np.exp(sign * 2j * np.pi * (mix_inc / float(1 << 32)) * n)


def stretch_ratio(period):
    """TX samples per RX sample when `period` RX samples span one FRAME."""
    return float(FRAME) / float(period)


def _sense_stretch(z, period, method="linear", phase0=0.0):
    """Resample RX capture onto the transmitter sample grid.

    TX index i maps to RX position pos[i] = phase0 + i * (period / FRAME),
    so one TX frame of FRAME samples spans `period` RX samples. On the boards
    period is about 16298, so FRAME/period is about 1.257 (upsampling).

    `phase0` is a fractional RX-sample timing offset. method='linear' is fast;
    method='fft' uses an FFT resampler.
    """
    n_out = int(round(z.size * FRAME / float(period)))
    if n_out < FRAME + CP:
        n_out = FRAME + CP
    if n_out == z.size and abs(phase0) < 1e-12 and method != "fft":
        return np.array(z, dtype=np.complex128, copy=True)
    if method == "fft" and abs(phase0) < 1e-12:
        try:
            from scipy.signal import resample as _sp_resample
            return np.asarray(_sp_resample(z, n_out), dtype=np.complex128)
        except Exception:
            pass
    pos = phase0 + np.arange(n_out, dtype=np.float64) * (float(period) / float(FRAME))
    pos = np.clip(pos, 0.0, float(z.size - 1))
    src = np.arange(z.size, dtype=np.float64)
    return np.interp(pos, src, np.real(z)) + 1j * np.interp(pos, src, np.imag(z))


def _training_body():
    """Peak-normalized training body, same construction as sense_tables.vh."""
    body = np.fft.ifft(TRAIN)
    return body / (np.max(np.abs(body)) + 1e-15)


TRAIN_BODY = _training_body()


def _training_template():
    body = np.fft.ifft(TRAIN)
    return np.concatenate([body[-CP:], body])


TEMPLATE = _training_template()


def _score_template(wave):
    nfft = 1 << int(np.ceil(np.log2(wave.size + TEMPLATE.size)))
    corr = np.fft.ifft(np.fft.fft(wave, nfft) * np.conj(np.fft.fft(TEMPLATE, nfft)))
    mag = np.abs(corr[:wave.size])
    peak_i = int(np.argmax(mag))
    med = float(np.median(mag)) + 1e-15
    return float(mag[peak_i] / med), peak_i, mag


def _score_body(wave):
    """Correlate with the 2048-sample training body (PL sense style)."""
    nfft = 1 << int(np.ceil(np.log2(wave.size + TRAIN_BODY.size)))
    corr = np.fft.ifft(np.fft.fft(wave, nfft) * np.conj(np.fft.fft(TRAIN_BODY, nfft)))
    mag = np.abs(corr[: max(0, wave.size - TRAIN_BODY.size + 1)])
    if mag.size == 0:
        return 0.0, 0, mag
    peak_i = int(np.argmax(mag))
    med = float(np.median(mag)) + 1e-15
    return float(mag[peak_i] / med), peak_i, mag


def _sinc_resample(z, period):
    """Linear resample onto the TX grid (wrapper around _sense_stretch)."""
    return _sense_stretch(z, period)


# Decode status labels for display and logging.
STATUS_VALID = "valid"          # checksum OK, counts as a decoded frame
STATUS_CANDIDATE = "candidate"  # magic OK but checksum failed
STATUS_NEAR = "near"            # magic within a few bits, frame index usable
STATUS_REJECTED = "rejected"    # no usable header


def _hamming16(a, b):
    return bin((int(a) ^ int(b)) & 0xFFFF).count("1")


def peek_header(bits):
    """Raw 48-bit header fields from demapped payload bits."""
    if bits is None or len(bits) < HEADER_BITS:
        return None
    magic, cursor = _take(bits, 16, 0)
    index, cursor = _take(bits, 8, cursor)
    count, cursor = _take(bits, 8, cursor)
    check, cursor = _take(bits, 16, cursor)
    return {
        "magic": int(magic),
        "index": int(index),
        "count": int(count),
        "checksum": int(check),
        "magic_hamming": _hamming16(magic, MAGIC),
    }


# axis_capture sends 4096 beats of 128 bits (8 int16 samples each), so one
# capture holds 4096 * 8 = 32768 samples per channel.
HW_CAPTURE_SAMPLES = 32768


def populated_length(ii, qq=None):
    """Index of first trailing all-zero sample; length of written DMA data.

    Allocated PYNQ buffers beyond the FPGA one-shot packet stay at zero.
    """
    ii = np.asarray(ii)
    if qq is None:
        abs_or = np.abs(ii)
    else:
        abs_or = np.maximum(np.abs(ii), np.abs(np.asarray(qq)))
    nz = np.flatnonzero(abs_or)
    if nz.size == 0:
        return 0
    return int(nz[-1]) + 1


def trim_capture(ii, qq, max_len=None):
    """Drop unwritten DMA tail (and optionally clamp to hardware max)."""
    n = populated_length(ii, qq)
    if max_len is not None:
        n = min(n, int(max_len))
    if n <= 0:
        return np.asarray(ii)[:0], np.asarray(qq)[:0], 0
    return np.asarray(ii)[:n], np.asarray(qq)[:n], n


def measure_period(ii, qq):
    """Estimate the frame period in RX samples from the capture autocorrelation.

    The period is the autocorrelation peak inside the legal frame band
    [12000, 20479]. Peaks outside that band (e.g. near the capture length)
    are not frame periods.
    """
    ii, qq, n_pop = trim_capture(ii, qq, max_len=HW_CAPTURE_SAMPLES)
    if n_pop < 8000:
        return {
            "period": HW_CAPTURE_SAMPLES - 1,
            "ratio": 0.0,
            "raw_lag": 0,
            "raw_ratio": 0.0,
            "strong": [],
            "stretch": stretch_ratio(HW_CAPTURE_SAMPLES - 1),
            "n_populated": n_pop,
        }
    z = ii.astype(np.float64) + 1j * qq.astype(np.float64)
    z = z - z.mean()
    n = int(z.size)
    ac = np.abs(np.fft.ifft(np.fft.fft(z) * np.conj(np.fft.fft(z))))
    med = float(np.median(ac[3000:8000])) + 1e-9
    # Wide search, reported for diagnostics only.
    hi = min(n - 1, max(9000, n - 1000))
    lo = min(8000, hi - 100)
    wide = lo + int(np.argmax(ac[lo:hi]))
    # Search the legal band; this sets the period.
    legal_lo, legal_hi = 12000, min(20479, n - 1)
    legal = ac[legal_lo: legal_hi + 1]
    peak_legal = legal_lo + int(np.argmax(legal))
    # Prefer the smaller of (peak, n-peak) when both are legal+strong.
    cand = [peak_legal]
    comp = n - peak_legal
    if legal_lo <= comp <= legal_hi:
        cand.append(comp)
    # Also try periods seen on the boards.
    for hint in (13776, 13784, 13790, 16294, 16296, 16298, 14934, 17007, wide, n - wide):
        hint = int(hint)
        if legal_lo <= hint <= legal_hi and hint not in cand:
            cand.append(hint)
    strong = [c for c in cand if float(ac[c] / med) >= 8.0]
    if strong:
        # Collapse complements to the smaller lag.
        collapsed = []
        for lag in sorted(strong):
            twin = n - lag
            if twin in collapsed:
                continue
            if twin in strong:
                lag = min(lag, twin)
            if lag not in collapsed:
                collapsed.append(lag)
        strong = collapsed
        prefer = [p for p in strong if 13750 <= p <= 13950 or 16280 <= p <= 16320]
        pool = prefer if prefer else strong
        period = max(pool, key=lambda lag: float(ac[lag]))
    else:
        # No strong peak, so take the best legal lag anyway.
        period = max(cand, key=lambda lag: float(ac[lag]))
        if period > n // 2 and (n - period) >= legal_lo:
            period = n - period
        period = int(np.clip(period, legal_lo, legal_hi))
        strong = []
    return {
        "period": int(period),
        "ratio": float(ac[period] / med),
        "raw_lag": int(wide),
        "raw_ratio": float(ac[wide] / med),
        "strong": strong,
        "stretch": stretch_ratio(period),
        "n_populated": int(n_pop),
        "legal_peak": int(peak_legal),
        "legal_ratio": float(ac[peak_legal] / med),
    }


def smooth_h16(h):
    """Average each used-bin channel with 8 neighbors on either side.

    Bins 0..7 and 632..639 stay raw. Those sit outside the picture carriers.
    Real and imaginary parts are averaged together, which is the same
    16-point sum the FPGA shifts by 4.
    """
    h = np.asarray(h, dtype=np.complex128)
    out = np.array(h, copy=True)
    acc = np.cumsum(h)
    for i in range(8, 632):
        last = i + 7
        first = i - 8
        prev = acc[first - 1] if first else 0.0
        out[i] = (acc[last] - prev) / 16.0
    return out


def _evm(cloud):
    if cloud.size == 0:
        return None
    ideal = QPSK[(np.real(cloud) < 0).astype(np.int64) * 2 + (np.imag(cloud) < 0).astype(np.int64)]
    return float(np.sqrt(np.mean(np.abs(cloud - ideal) ** 2) / (np.mean(np.abs(ideal) ** 2) + 1e-18)))


def iq_shift(ii, qq, skew):
    """Positive skew delays Q by that many samples relative to I."""
    skew = int(skew)
    ii = np.asarray(ii)
    qq = np.asarray(qq)
    if skew > 0:
        return ii[:-skew], qq[skew:]
    if skew < 0:
        s = -skew
        return ii[s:], qq[:-s]
    return ii, qq


def apply_iq_mu(wave, mu):
    """Undo a fixed I/Q image: y = x + mu * conj(x)."""
    mu = complex(mu)
    den = 1.0 - (abs(mu) ** 2)
    z = np.asarray(wave, dtype=np.complex128)
    if den < 0.05 or abs(mu) < 1e-6:
        return z
    return (z - mu * np.conj(z)) / den


def _channel_leak(wave, start, mu):
    """Energy of the training channel outside a short delay. Lower is better."""
    z = apply_iq_mu(wave, mu)
    spec = np.fft.fft(_body(z, start, 0))
    H = np.zeros(NFFT, dtype=np.complex128)
    known = np.abs(TRAIN) > 0
    H[known] = spec[known] / TRAIN[known]
    taps = np.abs(np.fft.ifft(H)) ** 2
    return float(np.sum(taps[64:NFFT - 64]) / (np.sum(taps) + 1e-18))


def estimate_iq_mu(wave, start):
    """Pick the I/Q image coefficient from the known training symbol.

    The right coefficient makes the training channel short. A clean capture
    stays at 0.
    """
    if start < 0 or start + FRAME > np.asarray(wave).size:
        return 0j
    best_mu = 0j
    best = _channel_leak(wave, start, 0j)
    base = best
    for br in np.linspace(-0.45, 0.45, 10):
        for bi in np.linspace(-0.45, 0.45, 10):
            mu = complex(float(br), float(bi))
            if abs(mu) >= 0.90:
                continue
            score = _channel_leak(wave, start, mu)
            if score < best:
                best = score
                best_mu = mu
    br0 = float(np.real(best_mu))
    bi0 = float(np.imag(best_mu))
    for br in np.linspace(br0 - 0.06, br0 + 0.06, 5):
        for bi in np.linspace(bi0 - 0.06, bi0 + 0.06, 5):
            mu = complex(float(br), float(bi))
            if abs(mu) >= 0.90:
                continue
            score = _channel_leak(wave, start, mu)
            if score < best:
                best = score
                best_mu = mu
    if best > base * 0.97:
        return 0j
    return best_mu


def _bin_noise(spec):
    mask = np.ones(spec.shape[-1], dtype=bool)
    mask[BINS] = False
    pwr = np.abs(spec[mask]) ** 2
    if pwr.size == 0:
        return 1e-12
    return float(np.median(pwr))


def align_iq_cloud(cloud):
    """Seat the four QPSK centers on the markers.

    One gain, one quadrature term, and one offset apply to every point.
    The spread inside each quadrant is unchanged.
    """
    cloud = np.asarray(cloud, dtype=np.complex128)
    if cloud.size < 64 or not np.all(np.isfinite(cloud)):
        return cloud
    before = _evm(cloud)
    if before is None:
        return cloud
    signs = (np.real(cloud) < 0).astype(np.int64) * 2 + (np.imag(cloud) < 0).astype(np.int64)
    ideal = QPSK[signs]
    design = np.column_stack([np.real(cloud), np.imag(cloud), np.ones(cloud.size)])
    ci, _, _, _ = np.linalg.lstsq(design, np.real(ideal), rcond=None)
    cq, _, _, _ = np.linalg.lstsq(design, np.imag(ideal), rcond=None)
    det = float(np.linalg.det(np.array([[ci[0], ci[1]], [cq[0], cq[1]]], dtype=np.float64)))
    if not np.isfinite(det) or abs(det) < 0.05 or abs(det) > 20.0:
        return cloud
    out = (design @ ci) + 1j * (design @ cq)
    if not np.all(np.isfinite(out)):
        return cloud
    after_signs = (np.real(out) < 0).astype(np.int64) * 2 + (np.imag(out) < 0).astype(np.int64)
    if float(np.mean(after_signs != signs)) > 0.20:
        return cloud
    after = _evm(out)
    if after is None or after > before:
        return cloud
    return out


def constellation_eq(wave, start):
    """Equalize one aligned frame for the live QPSK plot.

    The training symbol sets the gain of each carrier. Pilots on that data
    symbol set the common phase and a straight phase slope across frequency.
    Deep fades are left out of the cloud. ``align_iq_cloud`` then seats the
    four centers.
    """
    if start < 0 or start + FRAME > np.asarray(wave).size:
        return None
    spec0 = np.fft.fft(_body(wave, start, 0))
    h_train = spec0[BINS] / (TRAIN[BINS] + 1e-18)
    fft_k = BINS.astype(np.float64).copy()
    fft_k[fft_k > (NFFT // 2)] -= NFFT
    k_pilot = fft_k[PILOTS]
    slope_lim = 2.0 * np.pi * 4.0 / float(NFFT)
    parts = []
    for sym in range(1, 8):
        spec = np.fft.fft(_body(wave, start, sym))
        y = spec[BINS]
        n0 = _bin_noise(spec)
        ratio = y[PILOTS] / (h_train[PILOTS] + 1e-18)
        phase = np.unwrap(np.angle(ratio))
        if not np.all(np.isfinite(phase)):
            continue
        slope, intercept = np.polyfit(k_pilot, phase, 1)
        if (not np.isfinite(slope)) or abs(float(slope)) > slope_lim:
            intercept = float(np.angle(np.sum(ratio)))
            slope = 0.0
        ramp = float(intercept) + float(slope) * fft_k
        h = h_train * np.exp(1j * ramp)
        eq = y * np.conj(h) / (np.abs(h) ** 2 + n0 + 1e-18)
        med = float(np.median(np.abs(eq[PILOTS])))
        if med > 1e-9:
            eq = eq / med
        href = float(np.median(np.abs(h) ** 2))
        if (not np.isfinite(href)) or href <= 0.0:
            keep = INNER
        else:
            keep = INNER & ((np.abs(h) ** 2) >= (0.20 * href))
        if int(np.count_nonzero(keep)) >= 32:
            parts.append(eq[keep])
    if not parts:
        return None
    cloud = align_iq_cloud(np.concatenate(parts))
    evm = _evm(cloud)
    if evm is None:
        return None
    return cloud, evm


def equalize_frame(wave, start, smooth=1):
    """Full EQ diagnostics for one aligned FRAME starting at `start`.

    smooth=16 replaces each training-channel bin with the 16-bin average
    used by pl_ofdm_isac_rd_eq. The default leaves the per-bin estimate.
    """
    if start < 0 or start + FRAME > wave.size:
        return None
    y0 = np.fft.fft(_body(wave, start, 0))
    h = y0[BINS] / TRAIN[BINS]
    if int(smooth) > 1:
        h = smooth_h16(h)
    bits = np.zeros(PAYLOAD_BITS, dtype=np.uint8)
    cursor = 0
    pre_pts = []
    post_pts = []
    pilot_phases = []
    for sym in range(1, 8):
        spec = np.fft.fft(_body(wave, start, sym))
        raw = spec[BINS] / (h + 1e-18)  # zero-forcing, before phase correction
        # Same EQ as demod_at: conj(h)/|h|^2, then pilot common-phase correction.
        eq = spec[BINS] * np.conj(h) / (np.abs(h) ** 2 + 1e-18)
        ref = np.sum(eq[PILOTS])
        if abs(ref) > 0:
            pilot_phases.append(float(np.angle(ref)))
            eq = eq * np.exp(-1j * np.angle(ref))
        pre_pts.append(raw[INNER])
        post_pts.append(eq[INNER])
        data = eq[INNER]
        b0 = (np.real(data) < 0).astype(np.uint8)
        b1 = (np.imag(data) < 0).astype(np.uint8)
        pair = np.empty(b0.size * 2, dtype=np.uint8)
        pair[0::2] = b0
        pair[1::2] = b1
        bits[cursor:cursor + pair.size] = pair
        cursor += pair.size
    cloud_pre = np.concatenate(pre_pts)
    cloud_post = np.concatenate(post_pts)
    soft = unpack_payload(bits, require_checksum=False)
    hard = unpack_payload(bits, require_checksum=True)
    hdr = peek_header(bits)
    pixel_agree = None
    bit_errors = None
    if soft is not None:
        index, image, _ck = soft
        ref_img = render_frame(index)
        pixel_agree = float(np.mean(image == ref_img))
        ref_bits = pack_payload(index)
        bit_errors = int(np.count_nonzero(bits != ref_bits))
        status = STATUS_VALID if hard is not None else STATUS_CANDIDATE
        rec = {
            "status": status,
            "index": index,
            "image": image,
            "checksum_ok": hard is not None,
            "magic_hamming": 0,
            "evm": _evm(cloud_post),
            "evm_pre_cpe": _evm(cloud_pre),
            "evm_post": _evm(cloud_post),
            "pilot_phase_rms": float(np.sqrt(np.mean(np.asarray(pilot_phases) ** 2))) if pilot_phases else None,
            "pilot_phases": pilot_phases,
            "cloud_pre": cloud_pre,
            "cloud_post": cloud_post,
            "pixel_agree": pixel_agree,
            "bit_errors": bit_errors,
            "bits": bits,
            "header": hdr,
            "start": int(start),
            "timing_dt": None,
        }
    elif hdr is not None and hdr["magic_hamming"] <= 3 and hdr["index"] < N_FRAMES:
        # Header is close to MAGIC: keep the frame index without a full unpack.
        index = int(hdr["index"])
        rec = {
            "status": STATUS_NEAR,
            "index": index,
            "image": None,
            "checksum_ok": False,
            "magic_hamming": int(hdr["magic_hamming"]),
            "evm": _evm(cloud_post),
            "evm_pre_cpe": _evm(cloud_pre),
            "evm_post": _evm(cloud_post),
            "pilot_phase_rms": float(np.sqrt(np.mean(np.asarray(pilot_phases) ** 2))) if pilot_phases else None,
            "pilot_phases": pilot_phases,
            "cloud_pre": cloud_pre,
            "cloud_post": cloud_post,
            "pixel_agree": None,
            "bit_errors": None,
            "bits": bits,
            "header": hdr,
            "start": int(start),
            "timing_dt": None,
        }
    else:
        rec = {
            "status": STATUS_REJECTED,
            "index": None if hdr is None else int(hdr["index"]),
            "image": None,
            "checksum_ok": False,
            "magic_hamming": None if hdr is None else int(hdr["magic_hamming"]),
            "evm": _evm(cloud_post),
            "evm_pre_cpe": _evm(cloud_pre),
            "evm_post": _evm(cloud_post),
            "pilot_phase_rms": float(np.sqrt(np.mean(np.asarray(pilot_phases) ** 2))) if pilot_phases else None,
            "pilot_phases": pilot_phases,
            "cloud_pre": cloud_pre,
            "cloud_post": cloud_post,
            "pixel_agree": None,
            "bit_errors": None,
            "bits": bits,
            "header": hdr,
            "start": int(start),
            "timing_dt": None,
        }
    return rec


def _apply_cfo(wave, bins):
    """Residual CFO in cycles per OFDM frame (one bin = 1/FRAME)."""
    if bins == 0:
        return wave
    n = np.arange(wave.size, dtype=np.float64)
    return wave * np.exp(-2j * np.pi * float(bins) * n / float(FRAME))


def _try_demod_wave(wave, body_lag, mag):
    """Timing search. Returns (valid, candidates, rejected_n, best_evm, magic_hits, best_rec)."""
    starts = []
    order = np.argsort(mag)[::-1]
    top = float(mag[order[0]]) + 1e-15
    for idx in order[:12]:
        idx = int(idx)
        if mag[idx] < 0.22 * top:
            break
        start = idx - CP
        if start < 0 or start + FRAME > wave.size:
            continue
        if any(abs(start - s) < SPS // 2 for s in starts):
            continue
        starts.append(start)
    if not starts and 0 <= int(body_lag) - CP and int(body_lag) - CP + FRAME <= wave.size:
        starts.append(int(body_lag) - CP)

    valid = []
    candidates = []
    seen_v = set()
    seen_c = set()
    best_evm = None
    magic_hits = 0
    rejected = 0
    best_any = None
    for start0 in starts:
        local_best = None
        for dt in range(-48, 49):
            start = start0 + dt
            rec = equalize_frame(wave, start)
            if rec is None:
                continue
            if rec["evm"] is not None and (best_evm is None or rec["evm"] < best_evm):
                best_evm = rec["evm"]
            if rec["status"] == STATUS_REJECTED:
                rejected += 1
                # Keep the lowest-EVM record even if it was rejected.
                if best_any is None or (
                    rec["evm"] is not None
                    and (best_any["evm"] is None or rec["evm"] < best_any["evm"])
                ):
                    best_any = rec
                continue
            magic_hits += 1
            rec["timing_dt"] = int(dt)
            if local_best is None:
                local_best = rec
            elif rec["checksum_ok"] and not local_best["checksum_ok"]:
                local_best = rec
            elif rec["status"] != STATUS_NEAR and local_best["status"] == STATUS_NEAR:
                local_best = rec
            elif rec["checksum_ok"] == local_best["checksum_ok"] and rec["evm"] < local_best["evm"]:
                local_best = rec
        if local_best is None:
            continue
        if best_any is None or (
            local_best["checksum_ok"] and not best_any.get("checksum_ok")
        ) or (
            local_best.get("checksum_ok") == best_any.get("checksum_ok")
            and local_best["evm"] is not None
            and (best_any["evm"] is None or local_best["evm"] < best_any["evm"])
        ):
            best_any = local_best
        idx = local_best["index"]
        if local_best["checksum_ok"]:
            if idx not in seen_v:
                seen_v.add(idx)
                valid.append(local_best)
        else:
            if idx not in seen_c and idx not in seen_v:
                seen_c.add(idx)
                candidates.append(local_best)
    return valid, candidates, rejected, best_evm, magic_hits, best_any


def decode_capture(ii, qq, period):
    """Decode one DMA capture.

    Returns (valid_frames, train_score, info). valid_frames holds only
    checksum-OK frames; info['candidates'] holds frames with a good magic but
    a bad checksum. info also has sync, CFO, and constellation data for the
    notebook plots.

    Captures are trimmed to ``populated_length`` and clamped to
    ``HW_CAPTURE_SAMPLES`` (32768 samples per axis_capture shot).
    """
    ii, qq, n_pop = trim_capture(ii, qq, max_len=HW_CAPTURE_SAMPLES)
    if n_pop < FRAME // 2:
        empty = {
            "best_evm": None, "magic_hits": 0, "body_lag": None,
            "candidates": [], "rejected": 0, "cfo_bins": None,
            "mix_sign": None, "iq_swap": None, "conj": None,
            "timing_dt": None, "stretch": stretch_ratio(period),
            "cloud_pre": None, "cloud_post": None, "pilot_phase_rms": None,
            "best_record": None, "n_populated": n_pop,
            "capture_incomplete": True,
        }
        return [], 0.0, empty

    best = None
    for swap in (False, True):
        ia = qq if swap else ii
        qa = ii if swap else qq
        for sign in (-1.0, 1.0):
            mixed = _sense_mix(ia, qa, period, sign=sign)
            wave = _sense_stretch(mixed, period, method="linear")
            for flip in (False, True):
                cand = np.conj(wave) if flip else wave
                score, body_lag, mag = _score_body(cand[: min(cand.size, 28672)])
                if best is None or score > best[0]:
                    best = (score, mixed, sign, swap, flip, body_lag, mag, cand)
            if best is not None and best[0] >= 18.0:
                break
        if best is not None and best[0] >= 18.0:
            break

    empty_info = {
        "best_evm": None, "magic_hits": 0, "body_lag": None,
        "candidates": [], "rejected": 0, "cfo_bins": None,
        "mix_sign": None, "iq_swap": None, "conj": None,
        "timing_dt": None, "stretch": stretch_ratio(period),
        "cloud_pre": None, "cloud_post": None, "pilot_phase_rms": None,
        "best_record": None, "n_populated": n_pop, "capture_incomplete": False,
    }
    if best is None:
        return [], 0.0, empty_info

    score, mixed, sign, swap, flip, body_lag, mag, linear_wave = best
    valid = []
    candidates = []
    best_evm = None
    magic_hits = 0
    rejected = 0
    best_rec = None
    cfo_bins = 0
    best_wave = linear_wave
    best_lag = body_lag

    for bins in (0, 1, -1, 2, -2, 4, -4, 8, -8):
        cand = _apply_cfo(linear_wave, bins)
        sc, lag, mg = _score_body(cand[: min(cand.size, 28672)])
        v, c, rej, evm, hits, any_rec = _try_demod_wave(cand, lag, mg)
        if evm is not None and (best_evm is None or evm < best_evm):
            best_evm = evm
            best_wave, best_lag = cand, lag
            cfo_bins = bins
            if any_rec is not None:
                best_rec = any_rec
        magic_hits += hits
        rejected += rej
        if v:
            valid = v
            candidates = c
            score = max(score, sc)
            best_wave, best_lag = cand, lag
            cfo_bins = bins
            if any_rec is not None:
                best_rec = any_rec
            break
        if c and not candidates:
            candidates = c
            if any_rec is not None:
                best_rec = any_rec

    if not valid:
        wave_fft = _sense_stretch(mixed, period, method="fft")
        if flip:
            wave_fft = np.conj(wave_fft)
        for bins in (0, 1, -1, 2, -2, 4, -4):
            cand = _apply_cfo(wave_fft, bins)
            sc, lag, mg = _score_body(cand[: min(cand.size, 28672)])
            v, c, rej, evm, hits, any_rec = _try_demod_wave(cand, lag, mg)
            if evm is not None and (best_evm is None or evm < best_evm):
                best_evm = evm
                cfo_bins = bins
                if any_rec is not None:
                    best_rec = any_rec
            magic_hits += hits
            rejected += rej
            if v:
                valid = v
                candidates = c
                score = max(score, sc)
                best_lag = lag
                cfo_bins = bins
                if any_rec is not None:
                    best_rec = any_rec
                break
            if c and not candidates:
                candidates = c

    if not valid and not candidates:
        v, c, rej, evm, hits, any_rec = _try_demod_wave(best_wave, best_lag, mag)
        if evm is not None and (best_evm is None or evm < best_evm):
            best_evm = evm
        magic_hits += hits
        rejected += rej
        valid, candidates = v, c
        if any_rec is not None:
            best_rec = any_rec

    info = {
        "best_evm": best_evm,
        "magic_hits": magic_hits,
        "body_lag": int(best_lag),
        "candidates": candidates,
        "rejected": rejected,
        "cfo_bins": int(cfo_bins),
        "mix_sign": float(sign),
        "iq_swap": bool(swap),
        "conj": bool(flip),
        "timing_dt": None if best_rec is None else best_rec.get("timing_dt"),
        "stretch": stretch_ratio(period),
        "cloud_pre": None if best_rec is None else best_rec.get("cloud_pre"),
        "cloud_post": None if best_rec is None else best_rec.get("cloud_post"),
        "pilot_phase_rms": None if best_rec is None else best_rec.get("pilot_phase_rms"),
        "best_record": best_rec,
        "evm_pre_cpe": None if best_rec is None else best_rec.get("evm_pre_cpe"),
        "evm_post": None if best_rec is None else best_rec.get("evm_post"),
        "pixel_agree": None if best_rec is None else best_rec.get("pixel_agree"),
        "n_populated": n_pop,
        "capture_incomplete": bool(n_pop < HW_CAPTURE_SAMPLES),
    }
    return valid, float(score), info


def _demod_soft(wave, start):
    """Same equalizer as demod_at, but always returns EVM / magic status."""
    if start < 0 or start + FRAME > wave.size:
        return None
    y0 = np.fft.fft(_body(wave, start, 0))
    h = y0[BINS] / TRAIN[BINS]
    bits = np.zeros(PAYLOAD_BITS, dtype=np.uint8)
    cursor = 0
    pts = []
    for sym in range(1, 8):
        spec = np.fft.fft(_body(wave, start, sym))
        eq = spec[BINS] * np.conj(h) / (np.abs(h) ** 2 + 1e-18)
        ref = np.sum(eq[PILOTS])
        if abs(ref) > 0:
            eq = eq * np.exp(-1j * np.angle(ref))
        data = eq[INNER]
        b0 = (np.real(data) < 0).astype(np.uint8)
        b1 = (np.imag(data) < 0).astype(np.uint8)
        pair = np.empty(b0.size * 2, dtype=np.uint8)
        pair[0::2] = b0
        pair[1::2] = b1
        bits[cursor:cursor + pair.size] = pair
        cursor += pair.size
        pts.append(data)
    cloud = np.concatenate(pts)
    ideal = QPSK[(np.real(cloud) < 0).astype(np.int64) * 2 + (np.imag(cloud) < 0).astype(np.int64)]
    evm = float(np.sqrt(np.mean(np.abs(cloud - ideal) ** 2) / (np.mean(np.abs(ideal) ** 2) + 1e-18)))
    magic, _cursor = _take(bits, 16, 0)
    return {"evm": evm, "magic_ok": magic == MAGIC}


def make_tx_rf(frame_index=3, n_samples=32768, delay=1500, amp=0.35, phase=0.4, seed=1, noise=1e-4):
    """Known OFDM waveform using the HDL mixer step (FIF / FS_TX per sample)."""
    grids = video_grids()
    frame = _ofdm_frame(grids[int(frame_index) % N_FRAMES])
    bb = np.zeros(int(n_samples), dtype=np.complex128)
    stop = min(delay + frame.size, bb.size)
    bb[delay:stop] = frame[: stop - delay] * float(amp) * np.exp(1j * float(phase))
    n = np.arange(bb.size)
    rf = bb * np.exp(1j * 2.0 * np.pi * FIF * n / FS_TX)
    if noise and noise > 0:
        rng = np.random.default_rng(seed)
        rf = rf + (rng.normal(size=rf.size) + 1j * rng.normal(size=rf.size)) * float(noise)
    return rf


def resample_to_rx_period(rf, period, method="polyphase"):
    """Map TX-rate RF onto a receiver grid where `period` samples span one FRAME.

    Inverse of `_sense_stretch`: RX index k maps to TX position k * (FRAME/period).
    Use `polyphase` (FFT resample) while the signal still carries the 700 MHz
    IF, since linear interpolation distorts the IF carrier.
    """
    period = float(period)
    rx_n = int(round(rf.size * period / float(FRAME)))
    if method == "polyphase" or method == "fft":
        try:
            from scipy.signal import resample as _sp_resample
            return np.asarray(_sp_resample(rf, rx_n), dtype=np.complex128)
        except Exception:
            method = "sinc"
    if method == "sinc":
        return _interp(rf, np.arange(rx_n, dtype=np.float64) * (FRAME / period))
    pos = np.arange(rx_n, dtype=np.float64) * (FRAME / period)
    pos = np.clip(pos, 0.0, float(rf.size - 1))
    src = np.arange(rf.size, dtype=np.float64)
    return np.interp(pos, src, np.real(rf)) + 1j * np.interp(pos, src, np.imag(rf))


def make_board_capture(frame_index=3, period=16298, n_tx=40960, delay=0,
                       amp=0.35, phase=0.4, seed=1, noise=1e-5):
    """Simulated board capture for offline tests.

    Builds continuous TX baseband (tiled OFDM frames), resamples it so
    `period` RX samples span one FRAME, then adds the IF at the RX sample
    rate so the mix in ``decode_capture`` removes it. Adding the IF after
    resampling matches the ADC sampling the analog IF.
    """
    grids = video_grids()
    one = _ofdm_frame(grids[int(frame_index) % N_FRAMES])
    reps = max(2, int(np.ceil((n_tx + delay) / float(one.size))) + 1)
    bb = np.tile(one, reps)
    if delay:
        bb = np.concatenate([np.zeros(int(delay), dtype=np.complex128), bb])
    bb = bb[: int(n_tx) + int(delay)]
    bb = bb * float(amp) * np.exp(1j * float(phase))
    # Baseband SFO: period RX samples cover one FRAME of TX samples.
    rx_n = int(round(bb.size * float(period) / float(FRAME)))
    pos = np.arange(rx_n, dtype=np.float64) * (float(FRAME) / float(period))
    pos = np.clip(pos, 0.0, float(bb.size - 1))
    src = np.arange(bb.size, dtype=np.float64)
    rx_bb = np.interp(pos, src, np.real(bb)) + 1j * np.interp(pos, src, np.imag(bb))
    fs_rx = FS_TX * float(period) / float(FRAME)
    n = np.arange(rx_bb.size, dtype=np.float64)
    rf = rx_bb * np.exp(1j * 2.0 * np.pi * FIF * n / fs_rx)
    if noise and noise > 0:
        rng = np.random.default_rng(seed)
        rf = rf + (rng.normal(size=rf.size) + 1j * rng.normal(size=rf.size)) * float(noise)
    return rf


def self_test():
    grids = video_grids()
    for frame in range(N_FRAMES):
        got = unpack_payload(pack_payload(frame), require_checksum=True)
        if got is None or got[0] != frame or not np.array_equal(got[1], render_frame(frame)):
            raise SystemExit("payload round trip failed on frame %s" % frame)
    rf = make_tx_rf(frame_index=3, noise=1e-4)
    found, score, info = decode_capture(np.real(rf), np.imag(rf), FRAME)
    indexes = sorted(item["index"] for item in found)
    if indexes != [3]:
        raise SystemExit("capture decode got %s score %s" % (indexes, score))
    if not found[0].get("checksum_ok", False) or found[0].get("status") != STATUS_VALID:
        raise SystemExit("ideal decode must be checksum-valid, got %s" % found[0].get("status"))
    if not np.array_equal(found[0]["image"], render_frame(3)):
        raise SystemExit("decoded picture does not match frame 3")
    # Mild sample-clock stretch.
    period_mild = 20158
    rx_mild = resample_to_rx_period(rf, period_mild, method="sinc")
    found_m, score_m, _info_m = decode_capture(np.real(rx_mild), np.imag(rx_mild), period_mild)
    if sorted(item["index"] for item in found_m) != [3] or not found_m[0].get("checksum_ok", False):
        raise SystemExit("mild-stretch decode failed %s" % [r.get("status") for r in found_m])
    # Board-like stretch: 16298 RX samples per 20480 TX samples.
    period = 16298
    rx = make_board_capture(frame_index=3, period=period, noise=1e-5)
    found2, score2, info2 = decode_capture(np.real(rx), np.imag(rx), period)
    indexes2 = sorted(item["index"] for item in found2)
    if indexes2 != [3] or not found2[0].get("checksum_ok", False):
        raise SystemExit("board-period decode got %s score %s info %s" % (indexes2, score2, {
            "evm": info2.get("best_evm"), "cand": len(info2.get("candidates", [])),
            "status": None if not info2.get("best_record") else info2["best_record"].get("status"),
            "bit_errors": None if not info2.get("best_record") else info2["best_record"].get("bit_errors"),
        }))
    if not np.array_equal(found2[0]["image"], render_frame(3)):
        raise SystemExit("stretched picture mismatch")
    assert all(r.get("checksum_ok") for r in found2)
    print(
        "video link self-test ok, score %.1f / mild %.1f / board %.1f, "
        "evm %.3f, stretch %.6f, cfo_bins %s"
        % (score, score_m, score2, found2[0]["evm"], stretch_ratio(period), info2.get("cfo_bins"))
    )
    return grids


if __name__ == "__main__":
    self_test()
