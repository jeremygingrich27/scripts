#!/usr/bin/env python3
"""plot_phonopy_bands.py — plot a phonon band structure from phonopy's band.yaml.

Run it inside a phonopy directory. Reads ./band.yaml, writes ./band.png.

    cd .../phonopy_111
    plot_phonopy_bands.py                 # band.png
    plot_phonopy_bands.py --dos           # add the DOS panel (reads total_dos.dat)

Options:
        --dos         add a DOS panel
        --title TEXT  plot title          (default: the directory name)
        --ymin V      lower limit (THz)
        --ymax V      upper limit (THz)
        --pdf         also write band.pdf
"""
import argparse
import sys
from pathlib import Path

import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import yaml

COLOR = "#0072B2"


def read_band(path):
    d = yaml.safe_load(open(path))
    dist = np.array([p["distance"] for p in d["phonon"]])
    freq = np.array([[b["frequency"] for b in p["band"]] for p in d["phonon"]])

    seg = d.get("segment_nqpoint") or [len(dist)]
    ticks, i = [dist[0]], 0
    for n in seg:
        i += n
        ticks.append(dist[min(i, len(dist) - 1)])

    labels = d.get("labels")
    if labels:
        lab = [labels[0][0]] + [s[1] for s in labels]
        # phonopy stores the label verbatim from band.conf; shell quoting can
        # leave a doubled backslash, which mathtext rejects.
        lab = [l.replace("\\\\", "\\") for l in lab]
        lab = [f"${l}$" if l and not l.startswith("$") else l for l in lab]
    else:
        lab = [""] * len(ticks)
    return dist, freq, ticks, lab


def main():
    ap = argparse.ArgumentParser(
        description="Plot ./band.yaml as ./band.png. Run inside a phonopy directory.")
    ap.add_argument("--dos", action="store_true", help="add a DOS panel")
    ap.add_argument("--title", default=None, help="plot title (default: directory name)")
    ap.add_argument("--ymin", type=float, default=None, help="lower limit (THz)")
    ap.add_argument("--ymax", type=float, default=None, help="upper limit (THz)")
    ap.add_argument("--pdf", action="store_true", help="also write band.pdf")
    a = ap.parse_args()

    band = Path("band.yaml")
    if not band.is_file():
        print("ERROR: no band.yaml here. Run this inside a phonopy directory.",
              file=sys.stderr)
        return 1

    dist, freq, ticks, lab = read_band(band)
    title = a.title if a.title is not None else Path.cwd().parent.name

    dos = None
    if a.dos:
        p = Path("total_dos.dat")
        if p.is_file():
            dos = np.loadtxt(p)
        else:
            print("WARNING: --dos given but no total_dos.dat here", file=sys.stderr)

    plt.rcParams.update({
        "font.family": "serif", "font.size": 11, "mathtext.fontset": "cm",
        "axes.linewidth": 0.8, "xtick.direction": "in", "ytick.direction": "in",
        "ytick.minor.visible": True, "figure.dpi": 150, "savefig.dpi": 300,
        "savefig.bbox": "tight",
    })

    if dos is not None:
        fig, (ax, axd) = plt.subplots(
            1, 2, figsize=(7.2, 4.6), sharey=True,
            gridspec_kw={"width_ratios": [3.2, 1], "wspace": 0.05})
    else:
        fig, ax = plt.subplots(figsize=(6.0, 4.6))
        axd = None

    for j in range(freq.shape[1]):
        ax.plot(dist, freq[:, j], lw=0.6, color=COLOR, alpha=0.9)

    lo = a.ymin if a.ymin is not None else min(0.0, freq.min()) * 1.08
    hi = a.ymax if a.ymax is not None else freq.max() * 1.06
    ax.set_ylim(lo, hi)
    ax.set_xlim(dist[0], dist[-1])

    unstable = freq.min() < -1e-6
    if unstable:
        ax.axhspan(lo, 0.0, color="0.93", zorder=0)
        ax.axhline(0.0, lw=0.8, color="0.35", zorder=2)
    for t in ticks[1:-1]:
        ax.axvline(t, lw=0.6, color="0.75", zorder=1)
    ax.set_xticks(ticks)
    ax.set_xticklabels(lab)
    ax.set_ylabel("frequency (THz)")
    ax.tick_params(top=False, right=False)
    if title:
        ax.set_title(title, loc="left", fontsize=11)

    if axd is not None:
        axd.plot(dos[:, 1], dos[:, 0], lw=1.0, color=COLOR)
        axd.fill_betweenx(dos[:, 0], 0, dos[:, 1], color=COLOR, alpha=0.18)
        if unstable:
            axd.axhspan(lo, 0.0, color="0.93", zorder=0)
            axd.axhline(0.0, lw=0.8, color="0.35", zorder=2)
        axd.set_xlim(left=0)
        axd.set_xticks([])
        axd.set_xlabel("DOS")
        axd.tick_params(left=False, right=False, top=False)

    fig.savefig("band.png")
    if a.pdf:
        fig.savefig("band.pdf")
    print(f"min = {freq.min():.3f} THz   max = {freq.max():.3f} THz")
    print("wrote band.png" + (" and band.pdf" if a.pdf else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
