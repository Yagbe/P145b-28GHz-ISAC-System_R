# Draws the OFDM frame structure and the ISAC processing chain for slides.
# Writes PNG files to notebooks/out_diagrams, or to the folder given by --out.
#
#   python notebooks/isac_frame_diagram.py
#   python notebooks/isac_frame_diagram.py --out /tmp/isac_figs

from __future__ import annotations

import argparse
import os

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import FancyBboxPatch, FancyArrowPatch


def draw_frame_structure(path):
    fig, ax = plt.subplots(figsize=(11.5, 5.2))
    ax.set_xlim(0, 12)
    ax.set_ylim(0, 6)
    ax.axis("off")
    ax.set_title(
        "OFDM frame (video / ISAC) — 8 symbols, 20480 samples @ 1720.32 MS/s",
        fontsize=12,
        pad=8,
    )

    # Time-domain strip
    colors = {
        "cp": "#d9d9d9",
        "train": "#2c7fb8",
        "data": "#41ab5d",
        "pilot": "#fdae61",
        "guard": "#f0f0f0",
    }
    y0 = 4.2
    h = 0.9
    x = 0.4
    # 8 symbols, each drawn as CP + body
    for s in range(8):
        w_cp = 0.28
        w_body = 1.05
        ax.add_patch(
            FancyBboxPatch(
                (x, y0), w_cp, h, boxstyle="square,pad=0",
                facecolor=colors["cp"], edgecolor="k", linewidth=0.6,
            )
        )
        body_c = colors["train"] if s == 0 else colors["data"]
        ax.add_patch(
            FancyBboxPatch(
                (x + w_cp, y0), w_body, h, boxstyle="square,pad=0",
                facecolor=body_c, edgecolor="k", linewidth=0.6,
            )
        )
        label = "sym0\ntraining" if s == 0 else "sym%d\ndata+pilots" % s
        ax.text(x + w_cp + w_body / 2, y0 + h / 2, label, ha="center", va="center", fontsize=7, color="white" if s == 0 else "k")
        ax.text(x + w_cp / 2, y0 - 0.18, "CP\n512", ha="center", va="top", fontsize=6)
        ax.text(x + w_cp + w_body / 2, y0 - 0.18, "2048", ha="center", va="top", fontsize=6)
        x += w_cp + w_body + 0.08

    ax.text(0.4, 5.35, "Time →  one frame = 8 × (512 + 2048) = 20480 samples ≈ 11.9 µs", fontsize=9)

    # Frequency-domain resource grid sketch
    ax.text(0.4, 3.35, "Frequency-domain resource grid (one data symbol)", fontsize=10, fontweight="bold")
    ax.add_patch(FancyBboxPatch((0.4, 1.6), 5.2, 1.5, boxstyle="round,pad=0.02", facecolor="#fafafa", edgecolor="k", lw=0.8))
    ax.text(0.55, 2.85, "2048 FFT bins", fontsize=8)
    ax.text(0.55, 2.55, "640 active subcarriers (used)", fontsize=8)
    ax.text(0.55, 2.25, "80 pilots / data symbol  (every 8th used bin)  value = 1 + 0j", fontsize=8, color="#b35806")
    ax.text(0.55, 1.95, "Remaining active bins: QPSK image data (symbols 1–7) or training (symbol 0)", fontsize=8)
    ax.text(0.55, 1.7, "Guard / unused bins outside the 640 used carriers", fontsize=8, color="#666666")

    # Payload box
    ax.add_patch(FancyBboxPatch((6.0, 1.6), 5.5, 1.5, boxstyle="round,pad=0.02", facecolor="#f7fbff", edgecolor="k", lw=0.8))
    ax.text(6.15, 2.85, "Image payload (pack_payload)", fontsize=8, fontweight="bold")
    ax.text(6.15, 2.55, "magic 0xA55A  |  index 0..7  |  count = 8  |  XOR-16 checksum", fontsize=8)
    ax.text(6.15, 2.25, "64 × 36 pixels × 2 bits  →  2304 pixels", fontsize=8)
    ax.text(6.15, 1.95, "Eight prerecorded pictures; each dwells many frames on the TX", fontsize=8)
    ax.text(6.15, 1.7, "Checksum covers header + pixels — proof of exact recovery", fontsize=8)

    # Legend
    y = 0.9
    for label, c in (("CP", colors["cp"]), ("Training", colors["train"]), ("Data", colors["data"]), ("Pilots", colors["pilot"])):
        ax.add_patch(FancyBboxPatch((0.4 + (["CP", "Training", "Data", "Pilots"].index(label)) * 1.6, y), 0.35, 0.28, boxstyle="square,pad=0", facecolor=c, edgecolor="k", lw=0.5))
        ax.text(0.85 + (["CP", "Training", "Data", "Pilots"].index(label)) * 1.6, y + 0.14, label, va="center", fontsize=8)

    fig.tight_layout()
    fig.savefig(path, dpi=140)
    plt.close(fig)
    return path


def draw_pipeline(path):
    fig, ax = plt.subplots(figsize=(11.5, 6.0))
    ax.set_xlim(0, 12)
    ax.set_ylim(0, 8)
    ax.axis("off")
    ax.set_title("ISAC receiver processing (all real-time steps in FPGA PL)", fontsize=12, pad=8)

    def box(x, y, w, h, text, fc="#eef6fb"):
        ax.add_patch(
            FancyBboxPatch((x, y), w, h, boxstyle="round,pad=0.02", facecolor=fc, edgecolor="k", lw=0.9)
        )
        ax.text(x + w / 2, y + h / 2, text, ha="center", va="center", fontsize=8)

    def arrow(x1, y1, x2, y2):
        ax.add_patch(FancyArrowPatch((x1, y1), (x2, y2), arrowstyle="->", mutation_scale=10, lw=1.0, color="k"))

    # Main chain
    box(0.3, 6.4, 1.8, 0.8, "ADC I/Q\n(tile 2)")
    box(2.4, 6.4, 1.9, 0.8, "NCO mix +\nstretch")
    box(4.6, 6.4, 1.9, 0.8, "Training sync\n(coarse/fine)")
    box(6.8, 6.4, 1.9, 0.8, "CP remove\n+ FFT")
    box(9.0, 6.4, 2.4, 0.8, "Channel H\nfrom symbol 0")
    for x in (2.1, 4.3, 6.5, 8.7):
        arrow(x, 6.8, x + 0.3, 6.8)

    # Branch: sensing
    box(9.0, 4.6, 2.4, 1.0, "IFFT(H)\n512-bin delay\n+ baseline DIFF", fc="#fff7e6")
    arrow(10.2, 6.4, 10.2, 5.6)
    box(9.0, 2.8, 2.4, 1.0, "2D RD (RD bit)\npilots + training\n8×512 map", fc="#fff7e6")
    arrow(10.2, 4.6, 10.2, 3.8)

    # Branch: communications
    box(6.5, 4.6, 2.2, 1.0, "Symbols 1–7\nEQ = Y·conj(H)", fc="#eafaf1")
    arrow(7.75, 6.4, 7.6, 5.6)
    box(4.0, 4.6, 2.2, 1.0, "Pilot CPE\nphase correct", fc="#eafaf1")
    arrow(6.5, 5.1, 6.2, 5.1)
    box(1.5, 4.6, 2.2, 1.0, "QPSK demap\nheader + pixels", fc="#eafaf1")
    arrow(4.0, 5.1, 3.7, 5.1)
    box(1.5, 2.8, 2.2, 1.0, "Checksum\nSOFT / VALID\nimage BRAMs", fc="#eafaf1")
    arrow(2.6, 4.6, 2.6, 3.8)

    # Python
    box(4.5, 0.6, 5.5, 1.2, "Python / ARM: clocks, RFDC, arm PL, read BRAMs,\nplot image + constellation + range (cm)\n— no OFDM demap / EQ / sensing DSP", fc="#f5f5f5")
    arrow(2.6, 2.8, 5.5, 1.8)
    arrow(10.2, 2.8, 8.5, 1.8)

    ax.text(0.3, 7.6, "Shared front end", fontsize=9, fontweight="bold")
    ax.text(1.5, 5.85, "Communication path", fontsize=9, fontweight="bold", color="#1b7a3d")
    ax.text(9.0, 5.85, "Sensing path", fontsize=9, fontweight="bold", color="#a15c00")

    fig.tight_layout()
    fig.savefig(path, dpi=140)
    plt.close(fig)
    return path


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=None, help="output directory")
    args = ap.parse_args()
    out = args.out or os.path.join(os.path.dirname(os.path.abspath(__file__)), "out_diagrams")
    os.makedirs(out, exist_ok=True)
    p1 = draw_frame_structure(os.path.join(out, "ofdm_frame_structure.png"))
    p2 = draw_pipeline(os.path.join(out, "isac_processing_pipeline.png"))
    print("wrote", p1)
    print("wrote", p2)


if __name__ == "__main__":
    main()
