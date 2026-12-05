"""Write the eight picture grids for pl_ofdm_mod_video.

Symbol 0 of every picture is the training symbol. The script stops if that
symbol does not match artifacts/tx_grid_re.mem.
"""
from __future__ import annotations

import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "notebooks"))
sys.path.insert(0, str(ROOT))

from video_link import NFFT, TRAIN, q15_pair, video_grids  # noqa: E402
from p145b_wideband_tx.ofdm import build_grid  # noqa: E402
from p145b_wideband_tx.numerology import IQ_BASEBAND  # noqa: E402


def signed_mem(path: Path, count: int) -> np.ndarray:
    lines = [ln.strip() for ln in path.read_text(encoding="ascii").splitlines() if ln.strip()]
    vals = np.array([int(ln, 16) for ln in lines[:count]], dtype=np.int32)
    vals = np.where(vals >= 32768, vals - 65536, vals)
    return vals


def main() -> None:
    ref, _ = build_grid(np.random.default_rng(0), IQ_BASEBAND, training=True)
    if not np.allclose(ref, TRAIN):
        raise SystemExit("training grid does not match ofdm.build_grid")
    art = ROOT / "artifacts"
    old_re = signed_mem(art / "tx_grid_re.mem", NFFT)
    old_im = signed_mem(art / "tx_grid_im.mem", NFFT)
    got_re, got_im = q15_pair(TRAIN)
    if not np.array_equal(got_re, old_re) or not np.array_equal(got_im, old_im):
        raise SystemExit("symbol 0 does not match the transmitter memory")

    grids = video_grids()
    flat_re = []
    flat_im = []
    for frame in grids:
        re, im = q15_pair(frame)
        flat_re.append(re.reshape(-1))
        flat_im.append(im.reshape(-1))
    flat_re = np.concatenate(flat_re)
    flat_im = np.concatenate(flat_im)
    if flat_re.size != 8 * 8 * NFFT:
        raise SystemExit("grid length %s" % flat_re.size)

    def hex16(v: int) -> str:
        return f"{int(v) & 0xFFFF:04x}"

    (art / "tx_video_re.mem").write_text("\n".join(hex16(v) for v in flat_re) + "\n", encoding="ascii")
    (art / "tx_video_im.mem").write_text("\n".join(hex16(v) for v in flat_im) + "\n", encoding="ascii")
    print("wrote tx_video_re.mem and tx_video_im.mem", flat_re.size, "words")

    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    from video_link import render_frame

    fig, axes = plt.subplots(1, 8, figsize=(12, 2.2))
    for i, ax in enumerate(axes):
        ax.imshow(render_frame(i), cmap="gray", vmin=0, vmax=3, interpolation="nearest")
        ax.set_title(str(i), fontsize=8)
        ax.axis("off")
    fig.suptitle("Pictures looped by the transmitter", fontsize=11)
    fig.tight_layout()
    out = art / "video_tx_preview.png"
    fig.savefig(out, dpi=120)
    plt.close(fig)
    print("wrote", out)


if __name__ == "__main__":
    main()
