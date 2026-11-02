#!/usr/bin/env python3
"""gen_adatom_111.py — pw.x scf inputs for ONE adatom on a rocksalt (111) slab
(hexagonal cell), or the matching clean-slab reference.

Written 2026-10-16 at Jeremy's request (he asked me to write it directly).
Inputs only: no running, harvesting or plotting.

    gen_adatom_111.py --slab-in SLAB/scf.in --slab-out SLAB/scf.out --n 2 \
        --adatom Sc --sites top,hcp,fcc,bridge --height 1.3242 --outdir OUT
    gen_adatom_111.py --slab-in ... --slab-out ... --n 2 --outdir OUT/clean   (no --adatom)

Geometry
  slab      : cell from --slab-in, positions from the "final coordinates" block
              of --slab-out (relax run), else from --slab-in. Repeated n x n in plane.
  sites     : read off the slab's own top three planes, in 1x1 crystal units
                top    = xy of the top-plane atom
                hcp    = xy of the 2nd-plane atom
                fcc    = xy of the 3rd-plane atom
                bridge = midpoint of hcp and fcc (= midway between two top atoms)
              grid:M  = triangular grid over the top-hcp-fcc wedge, M divisions
                        per side, (M+1)(M+2)/2 points, named g<i>_<j>
              The adatom goes over the ORIGIN 1x1 cell of the supercell.
  height    : adatom z = top-plane z + --height (angstrom), same for every site

Every input: scf, nspin 2, ecutwfc --ecut, gaussian 0.01 Ry, dipole correction
(tefield/dipfield, edir 3, emaxpos 0.95, eopreg 0.10, eamp 0), K_POINTS k k 1.
The adatom is its own species (Sc1 / N1, same pseudo) with starting
magnetization --start-mag; slab species start at 0. If the slab has a Hubbard U
on Sc, a Sc1 adatom gets the same U. --seed-d2 adds starting_ns_eigenvalue for
the Sc1 adatom: spin-up d orbitals 4 and 5 = 1, all others 0 (as atom_Sc_nsd2).
pseudo_dir is copied unchanged from --slab-in (must be valid where it runs).
"""

import argparse
import os
import re

MASS = {"Sc": 44.956, "N": 14.007}
DIPOLE = {"edir": "3", "eamp": "0.0", "emaxpos": "0.9500", "eopreg": "0.1000"}


# ---------------------------------------------------------------- reading
def read_slab_in(path):
    """Cell (angstrom), species {sym: upf}, pseudo_dir, Hubbard U lines, positions."""
    text = open(path).read()
    lines = text.splitlines()
    cell = None
    for i, ln in enumerate(lines):
        if re.match(r"(?i)^\s*CELL_PARAMETERS\s*\(?\s*angstrom", ln):
            cell = [[float(x) for x in lines[i + k].split()[:3]] for k in (1, 2, 3)]
    if cell is None:
        raise SystemExit("slab-in: need CELL_PARAMETERS (angstrom)")
    species = {}
    i = next(i for i, ln in enumerate(lines) if ln.strip().upper().startswith("ATOMIC_SPECIES"))
    for ln in lines[i + 1:]:
        parts = ln.split()
        if len(parts) != 3:
            break
        species[parts[0]] = parts[2]
    pseudo_dir = re.search(r"pseudo_dir\s*=\s*'([^']+)'", text).group(1)
    hubbard = re.findall(r"(?m)^\s*U\s+(\S+)-(\S+)\s+([\d.]+)", text)   # [(sym, orb, U)]
    nat = int(re.search(r"nat\s*=\s*(\d+)", text).group(1))
    i = next(i for i, ln in enumerate(lines) if ln.strip().upper().startswith("ATOMIC_POSITIONS"))
    if "crystal" not in lines[i].lower():
        raise SystemExit("slab-in: ATOMIC_POSITIONS must be crystal")
    atoms = [(p[0], [float(x) for x in p[1:4]]) for p in (ln.split() for ln in lines[i + 1:i + 1 + nat])]
    return cell, species, pseudo_dir, hubbard, atoms


def read_final_positions(path):
    """Positions from the last 'Begin final coordinates' block, or None."""
    out = open(path).read()
    if "Begin final coordinates" not in out:
        return None
    block = out.split("Begin final coordinates")[-1].split("End final coordinates")[0]
    atoms = []
    for ln in block.split("ATOMIC_POSITIONS")[1].splitlines()[1:]:
        p = ln.split()
        if len(p) >= 4 and p[0][0].isalpha():
            atoms.append((p[0], [float(x) for x in p[1:4]]))
    return atoms


# ---------------------------------------------------------------- geometry
def planes_from_top(atoms, c):
    """Atoms of the top three planes (one atom per plane in a 1x1 (111) cell)."""
    order = sorted(atoms, key=lambda a: -a[1][2])
    top, second, third = order[0], order[1], order[2]
    if order[0][1][2] - order[1][1][2] < 0.2 / c:
        raise SystemExit("top plane holds more than one atom: not a 1x1 (111) slab")
    return top, second, third


def site_list(spec, top, hcp, fcc, cell):
    """[(name, fx, fy)] in 1x1 crystal units for --sites."""
    def cart(f):
        return [f[0] * cell[0][i] + f[1] * cell[1][i] for i in (0, 1)]

    def dist(f, g):
        a, b = cart(f), cart(g)
        return ((a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2) ** 0.5

    def images(f):                              # the 3 images nearest to top
        cands = [[f[0] + i, f[1] + j] for i in (-1, 0, 1) for j in (-1, 0, 1)]
        return sorted(cands, key=lambda g: round(dist(g, T), 6))[:3]

    T = top[1][:2]
    # hcp and fcc images that, with top, make the compact wedge triangle
    # (all three sides a/sqrt3): first pair with the shortest hcp-fcc distance
    H, F = min(((h, f) for h in images(hcp[1][:2]) for f in images(fcc[1][:2])),
               key=lambda hf: round(dist(*hf), 6))
    named = {"top": T, "hcp": H, "fcc": F, "bridge": [(h + f) / 2 for h, f in zip(H, F)]}
    sites = []
    for s in spec.split(","):
        if s in named:
            sites.append((s, *named[s]))
        elif s.startswith("grid:"):
            m = int(s.split(":")[1])
            for i in range(m + 1):              # i steps toward hcp, j toward fcc
                for j in range(m + 1 - i):
                    x = T[0] + i / m * (H[0] - T[0]) + j / m * (F[0] - T[0])
                    y = T[1] + i / m * (H[1] - T[1]) + j / m * (F[1] - T[1])
                    sites.append((f"g{i:02d}_{j:02d}", x, y))
        else:
            raise SystemExit(f"unknown site '{s}'")
    return sites


def supercell(atoms, n):
    return [(sym, [(f[0] + i) / n, (f[1] + j) / n, f[2]])
            for i in range(n) for j in range(n) for sym, f in atoms]


# ---------------------------------------------------------------- writing
def write_input(path, cell, n, k, atoms, species, pseudo_dir, hubbard, args, ad_sym):
    kinds = list(species)                       # slab species, in slab order
    if ad_sym:
        kinds.append(ad_sym + "1")
    sysl = [
        "  ibrav = 0", f"  nat = {len(atoms)}", f"  ntyp = {len(kinds)}",
        f"  ecutwfc = {args.ecut}", "  occupations = 'smearing'",
        "  smearing = 'gaussian'", "  degauss = 0.01", "  nspin = 2",
    ]
    for idx, kind in enumerate(kinds, 1):
        mag = args.start_mag if kind.endswith("1") else 0.0
        sysl.append(f"  starting_magnetization({idx}) = {mag}")
    if args.seed_d2 and ad_sym == "Sc":
        isp = len(kinds)
        for spin in (1, 2):
            for m in range(1, 6):
                occ = 1.0 if (spin == 1 and m in (4, 5)) else 0.0
                sysl.append(f"  starting_ns_eigenvalue({m},{spin},{isp}) = {occ}")
    sysl += [f"  {key} = {val}" for key, val in DIPOLE.items()]

    txt = ["&CONTROL", "  calculation = 'scf'", "  prefix = 'ScN'",
           f"  pseudo_dir = '{pseudo_dir}'", "  verbosity = 'high'", "  disk_io = 'low'",
           "  tprnfor = .true.", "  tefield = .true.", "  dipfield = .true.", "/",
           "&SYSTEM", *sysl, "/",
           "&ELECTRONS", "  conv_thr = 1.0e-8", f"  mixing_beta = {args.mixing_beta}",
           f"  electron_maxstep = {args.maxstep}", "/",
           "ATOMIC_SPECIES"]
    for kind in kinds:
        base = kind.rstrip("1")
        txt.append(f"  {kind:3s} {MASS[base]:7.3f}  {species[base]}")
    txt.append("ATOMIC_POSITIONS (crystal)")
    for sym, f in atoms:
        txt.append("  {:3s} {:16.10f} {:16.10f} {:16.10f}".format(sym, *f))
    txt.append("CELL_PARAMETERS (angstrom)")
    for r, v in enumerate(cell):                # a1, a2 scaled by n; c unchanged
        scale = n if r < 2 else 1
        txt.append("  {:18.12f} {:18.12f} {:18.12f}".format(*(scale * x for x in v)))
    txt += ["K_POINTS automatic", f"  {k} {k} 1  0 0 0"]
    if hubbard:
        txt.append("HUBBARD (ortho-atomic)")
        for sym, orb, u in hubbard:
            txt.append(f"U {sym}-{orb} {u}")
            if ad_sym == sym:
                txt.append(f"U {sym}1-{orb} {u}")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as fh:
        fh.write("\n".join(txt) + "\n")


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("--slab-in", required=True, help="relaxed 1x1 slab input (cell, species, U)")
    p.add_argument("--slab-out", help="its scf.out (final coordinates); omit to use slab-in positions")
    p.add_argument("--n", type=int, required=True, help="lateral supercell n x n")
    p.add_argument("--k", type=int, help="in-plane k mesh (default 12 // n)")
    p.add_argument("--adatom", choices=["Sc", "N"], help="omit for the clean-slab reference")
    p.add_argument("--sites", default="top", help="comma list: top,hcp,fcc,bridge,grid:M")
    p.add_argument("--height", type=float, help="adatom height above the top plane, angstrom")
    p.add_argument("--seed-d2", action="store_true", help="seed two spin-up d orbitals on Sc1")
    p.add_argument("--start-mag", type=float, default=0.5)
    p.add_argument("--ecut", type=float, default=90)
    p.add_argument("--mixing-beta", type=float, default=0.2)
    p.add_argument("--maxstep", type=int, default=300)
    p.add_argument("--outdir", required=True)
    args = p.parse_args()

    cell, species, pseudo_dir, hubbard, atoms = read_slab_in(args.slab_in)
    if args.slab_out:
        final = read_final_positions(args.slab_out)
        if final is None:
            raise SystemExit("slab-out has no final coordinates block")
        atoms = final
    c = cell[2][2]
    k = args.k or 12 // args.n
    top, second, third = planes_from_top(atoms, c)
    slab = supercell(atoms, args.n)
    print(f"slab {args.slab_in}: {len(atoms)} atoms, top plane {top[0]} at z = {top[1][2] * c:.4f} A")
    print(f"supercell {args.n}x{args.n}, k {k}x{k}x1, ecut {args.ecut}")

    if not args.adatom:                         # clean reference
        write_input(os.path.join(args.outdir, "scf.in"), cell, args.n, k, slab,
                    species, pseudo_dir, hubbard, args, None)
        print(f"  clean -> {args.outdir}/scf.in ({len(slab)} atoms)")
        return
    if args.height is None:
        raise SystemExit("--height is required with --adatom")
    z = top[1][2] + args.height / c
    for name, fx, fy in site_list(args.sites, top, second, third, cell):
        ad = (args.adatom + "1", [fx / args.n, fy / args.n, z])
        out = os.path.join(args.outdir, name, "scf.in")
        write_input(out, cell, args.n, k, slab + [ad], species, pseudo_dir, hubbard,
                    args, args.adatom)
        print(f"  {name:8s} 1x1 ({fx:.4f}, {fy:.4f})  z = {z * c:.4f} A -> {out}")


if __name__ == "__main__":
    main()
