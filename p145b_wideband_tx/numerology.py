"""P145b wideband TX numerology.

The RFDC analog rate is fixed at 3.84 GS/s (x2 interpolation from Fs_ofdm).
Occupied bandwidth is N_used * Fs_ofdm / N_FFT.
"""

from dataclasses import dataclass


@dataclass(frozen=True)
class WidebandTxNumerology:
    fabric_hz: float = 240e6
    ssr: int = 8
    rfdc_analog_hz: float = 3.84e9
    rfdc_interpolation: int = 2
    n_fft: int = 2048
    n_used: int = 1200
    cp_len: int = 512  # N_FFT / 4
    n_train_symbols: int = 1
    n_data_symbols: int = 7
    nco_hz: float = 1.15e9
    # Complex mix before the I/Q split. 0 gives baseband I/Q (0-562 MHz);
    # about 700 MHz gives the LD/EVK low-IF band (400-1000 MHz on each SMA).
    if_shift_hz: float = 0.0
    require_occupied_gt_1ghz: bool = True
    evk_iq_limit_hz: float = 1.0e9
    # ADC-LD-BB (Anaren B0430J50100AHF, board SV600734-A01): 400 MHz–3 GHz.
    balun_floor_hz: float = 400e6
    sample_format: str = "sfix16"
    qpsk_scale: float = 0.7  # peak headroom vs full-scale int16

    @property
    def fs_ofdm(self) -> float:
        return self.fabric_hz * self.ssr

    @property
    def delta_f(self) -> float:
        return self.fs_ofdm / self.n_fft

    @property
    def occupied_bw(self) -> float:
        return self.n_used * self.delta_f

    @property
    def samples_per_symbol(self) -> int:
        return self.n_fft + self.cp_len

    @property
    def n_symbols(self) -> int:
        return self.n_train_symbols + self.n_data_symbols

    @property
    def n_samples(self) -> int:
        return self.n_symbols * self.samples_per_symbol

    @property
    def n_beats(self) -> int:
        assert self.n_samples % self.ssr == 0
        return self.n_samples // self.ssr

    @property
    def axis_width_bits(self) -> int:
        # 16-bit I + 16-bit Q per sample, SSR samples per beat
        return self.ssr * 32

    @property
    def if_lower_hz(self) -> float:
        return self.nco_hz - self.occupied_bw / 2

    @property
    def if_upper_hz(self) -> float:
        return self.nco_hz + self.occupied_bw / 2

    @property
    def analog_lo_hz(self) -> float:
        """Expected C2R NCO-0 slab on each SMA after optional complex mix."""
        if self.if_shift_hz:
            return self.if_shift_hz - self.occupied_bw / 2
        return 0.0

    @property
    def analog_hi_hz(self) -> float:
        if self.if_shift_hz:
            return self.if_shift_hz + self.occupied_bw / 2
        return self.occupied_bw / 2

    @property
    def nyquist_hz(self) -> float:
        return self.rfdc_analog_hz / 2

    def validate(self) -> None:
        if abs(self.fs_ofdm * self.rfdc_interpolation - self.rfdc_analog_hz) > 1:
            raise ValueError("Fs_ofdm * interpolation must equal RFDC analog Fs")
        if abs(self.fs_ofdm / self.fabric_hz - self.ssr) > 1e-9:
            raise ValueError("SSR must equal Fs_ofdm / fabric")
        if self.n_used % 2:
            raise ValueError("N_used must be even so +/- bins are symmetric")
        if self.require_occupied_gt_1ghz:
            if self.occupied_bw <= 1e9:
                raise ValueError("Occupied BW must exceed 1 GHz")
            if self.if_lower_hz <= self.balun_floor_hz:
                raise ValueError("IF lower edge must stay above the balun floor")
            if self.if_upper_hz >= self.nyquist_hz:
                raise ValueError("IF upper edge must stay in the first Nyquist zone")
        if self.if_shift_hz:
            if self.analog_lo_hz + 1 < self.balun_floor_hz:
                raise ValueError("Shifted slab starts below the LD 400 MHz floor")
            if self.analog_hi_hz > self.evk_iq_limit_hz + 1e6:
                raise ValueError("Shifted slab exceeds EVK I/Q ~1 GHz")
            step = self.fs_ofdm / self.n_samples
            turns = self.if_shift_hz / step
            if abs(turns - round(turns)) > 1e-6:
                raise ValueError("if_shift_hz must close on the looped frame")


def iq_shift_numerology(
    target_if_hz: float = 700e6,
    occupied_hz: float = 600e6,
) -> WidebandTxNumerology:
    """600 MHz OFDM, complex-mixed to ~700 MHz. Analog I and Q: 400–1000 MHz."""
    proto = WidebandTxNumerology(require_occupied_gt_1ghz=False)
    n_used = int(round(occupied_hz / proto.delta_f))
    if n_used % 2:
        n_used += 1
    step = proto.fs_ofdm / proto.n_samples
    if_hz = round(target_if_hz / step) * step
    n = WidebandTxNumerology(
        n_used=n_used,
        nco_hz=0.0,
        if_shift_hz=if_hz,
        require_occupied_gt_1ghz=False,
    )
    n.validate()
    return n


NUMEROLOGY = WidebandTxNumerology()
NUMEROLOGY.validate()
IQ_SHIFT = iq_shift_numerology()
# Same 640-bin frame as IQ_SHIFT, no software mix. PL mixer applies 700.03125 MHz.
IQ_BASEBAND = WidebandTxNumerology(
    n_used=IQ_SHIFT.n_used,
    nco_hz=0.0,
    if_shift_hz=0.0,
    require_occupied_gt_1ghz=False,
)
IQ_BASEBAND.validate()
