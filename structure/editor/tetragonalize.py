#!/usr/bin/env python3
"""tetragonalize.py — force a POSCAR onto an exactly tetragonal cell, or check
how far one has drifted off it.

Relaxation seeds carry small off-diagonal terms and a/b splits from their
unconstrained parents -- typically 1e-4 Ang. Symmetry finders work to a
tolerance, so a cell that is a few 1e-4 off square can be classified
orthorhombic or monoclinic instead of tetragonal, changing the space group and
(for phonopy) the number of displacements. Seed exactly tetragonal, then check
whether the relaxation drifts back off: drift is a physical result, leftover
parent noise is not.

Usage:
    tetragonalize.py FILE [-o OUT]              rewrite FILE as tetragonal
    tetragonalize.py FILE --check [--tol X]     report only; exit 1 if off
    tetragonalize.py FILE --reference SEED      also report drift vs SEED
"""
import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import poscar_lib as pl  # noqa: E402


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("file", help="POSCAR or CONTCAR")
    ap.add_argument("-o", "--out", help="output file (default: overwrite FILE)")
    ap.add_argument("--check", action="store_true",
                    help="report deviation only; write nothing")
    ap.add_argument("--tol", type=float, default=1e-6,
                    help="tolerance in Ang for --check (default: 1e-6)")
    ap.add_argument("--reference", help="also report drift in a and c vs this file")
    ap.add_argument("--snap", nargs="?", type=int, const=4, default=None,
                    metavar="DENOM",
                    help="snap fractional coordinates to the nearest multiple of "
                         "1/DENOM (default 4). The ideal t-CuO 64-atom cell sits "
                         "on quarters exactly; relaxations leave ~1e-4 of scatter "
                         "that is enough to drop the detected space group.")
    ap.add_argument("--snap-max", type=float, default=1e-2,
                    help="refuse to snap if any coordinate is further than this "
                         "from its target (default 1e-2) -- guards against "
                         "erasing a real distortion")
    ap.add_argument("-q", "--quiet", action="store_true")
    args = ap.parse_args()

    st = pl.read_structure(args.file)
    dev = pl.tetragonal_deviation(st["cell"])

    if not args.quiet:
        print(f"{args.file}")
        print(pl.format_deviation(dev, "    "))

    if args.reference:
        ref = pl.tetragonal_deviation(pl.read_structure(args.reference)["cell"])
        da, dc = dev["a"] - ref["a"], dev["c"] - ref["c"]
        ca, ca_ref = dev["c"] / dev["a"], ref["c"] / ref["a"]
        print(f"    -- vs {args.reference}")
        print(f"    da           = {da:+.6f} Ang  ({100 * da / ref['a']:+.3f} %)")
        print(f"    dc           = {dc:+.6f} Ang  ({100 * dc / ref['c']:+.3f} %)")
        print(f"    c/a          = {ca:.6f}  (seed {ca_ref:.6f}, {ca - ca_ref:+.6f})")

    if args.check:
        ok = dev["worst"] <= args.tol
        print(f"    {'OK' if ok else 'OFF'}: worst {dev['worst']:.3e} Ang "
              f"vs tol {args.tol:.1e}")
        return 0 if ok else 1

    new_st, _ = pl.tetragonalize(st)

    if args.snap:
        import numpy as np
        frac = new_st["frac"] % 1.0
        target = np.round(frac * args.snap) / args.snap
        snap_dev = np.abs(frac - target)          # NOT `dev`: that holds the
        worst = float(snap_dev.max())             # tetragonal deviation dict
        if worst > args.snap_max:
            print(f"    REFUSING to snap: worst coordinate is {worst:.3e} from a "
                  f"multiple of 1/{args.snap}, above --snap-max {args.snap_max:.1e}. "
                  f"That may be a real distortion, not noise.", file=sys.stderr)
            return 2
        n_moved = int((snap_dev.max(axis=1) > 1e-12).sum())
        # Wrap AFTER rounding, not only before: a coordinate just under 1
        # survives the modulo and then rounds up to exactly 1.0, which is the
        # same site as 0 but writes out wrong.
        new_st["frac"] = target % 1.0
        if not args.quiet:
            print(f"    snapped to 1/{args.snap}: {n_moved} of {len(frac)} atoms, "
                  f"max {worst:.3e} removed")

    out = args.out or args.file
    pl.write_structure(out, new_st)
    after = pl.tetragonal_deviation(new_st["cell"])
    if not args.quiet:
        print(f"    -> wrote {out}: a = b = {after['a']:.10f}, c = {after['c']:.10f}"
              f"  (removed {dev['worst']:.3e} Ang)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
