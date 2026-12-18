#!/usr/bin/env python3
"""apply_structure.py — copy the cell + atomic positions from one pw.x input
into another, leaving everything else (namelists, ecut, k-mesh, ...) untouched.

Glue for the final workflow: after the tight vc-relax converges, its relaxed
geometry lives in relax.in (update_structure.py writes it back). This copies that
geometry into scf.in so the phonon scf runs at the relaxed structure:

    python3 apply_structure.py final/relax.in final/scf.in

Both files must be ibrav=0 with explicit CELL_PARAMETERS and ATOMIC_POSITIONS
(the toolkit convention); the destination's cards are rewritten in place.

Amendment 2026-12-17 (TiN_Growth): --positions-from-output takes SRC as a finished fixed-cell relax OUTPUT and
copies only its final atomic positions into DST, keeping DST's cell and its if_pos flags (fixed atoms stay fixed).
For restarting a relaxation from where it stopped:

    python3 apply_structure.py --positions-from-output run/scf.out run/restart_1/scf.in
Amendment 2026-12-18: atoms are matched by element, so DST may label a species differently (Ti1, the spin-polarized
adatom species of make_deposition.py --spin); DST's labels are kept. For a spin SCF at a relaxed geometry:
    python3 apply_structure.py --positions-from-output case/relaxed/scf.out case/spin_scf/scf.in
"""

import argparse
import sys

try:
    from . import qe_input as qi        # imported as part of the qe_scripts package
    from . import qe_output as qo
    from . import make_deposition as md
except ImportError:
    import qe_input as qi                # run directly by path (its dir is on sys.path)
    import qe_output as qo
    import make_deposition as md


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__,
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("src", help="input to copy the structure FROM (e.g. relax.in)")
    p.add_argument("dst", help="input to copy the structure INTO (e.g. scf.in)")
    p.add_argument("--positions-from-output", action="store_true",
                   help="SRC is a relax output: copy its final positions only, keep DST's cell and if_pos flags")
    args = p.parse_args(argv)

    if args.positions_from_output:
        final = qo.final_positions(open(args.src).read())
        if final is None:
            sys.exit(f"apply_structure: no final coordinates in {args.src}")
        dst = qi.read_input(args.dst)
        _unit, rows = md.get_atoms(dst)
        element = lambda lab: lab.rstrip("0123456789")     # Ti1 (a spin species) counts as Ti
        if [element(lab) for lab, _xyz, _e in rows] != [element(lab) for lab, _xyz in final]:
            sys.exit("apply_structure: atoms in the output and the input differ")
        dst = md.set_atoms(dst, [(lab, xyz, flags) for (lab, _old, flags), (_lab, xyz) in zip(rows, final)])
        with open(args.dst, "w") as fh:
            fh.write(dst)
        print(f"  [apply] final positions {args.src} -> {args.dst} (cell and fixed atoms kept)")
        return

    src = qi.read_input(args.src)
    cell = qi.get_cell(src)
    _, atoms = qi.get_positions(src)

    dst = qi.read_input(args.dst)
    dst = qi.set_cell(dst, cell)
    dst = qi.set_positions(dst, atoms)
    with open(args.dst, "w") as fh:
        fh.write(dst)
    print(f"  [apply] copied structure {args.src} -> {args.dst}")


if __name__ == "__main__":
    sys.exit(main())
