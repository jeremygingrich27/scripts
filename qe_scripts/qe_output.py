"""qe_output.py — read the relaxed structure out of a pw.x vc-relax output.

Narrow on purpose: it parses the `Begin final coordinates ... End final
coordinates` block that pw.x prints once a (vc-)relax has converged, returning
the cell in angstrom, the atomic positions in crystal (fractional) coordinates,
and the final total energy.

Amendment 2026-12-17 (TiN_Growth Stage 1): total_energy, surface_area, surface_energy, final_positions (relax
outputs, no cell) and plane_shifts, for
surface energies of rocksalt slabs, polar ones included.
"""

import math
import re

BOHR_TO_ANG = 0.52917721
RY_TO_EV = 13.605693


# --------------------------------------------------------------------------
#  Geometry helpers (shared by the reiteration step)
# --------------------------------------------------------------------------
def vlen(v):
    return math.sqrt(sum(c * c for c in v))


def angle(a, b):
    dot = sum(x * y for x, y in zip(a, b))
    return math.degrees(math.acos(max(-1.0, min(1.0, dot / (vlen(a) * vlen(b))))))


def lattice_constants(cell):
    """(a, b, c, alpha, beta, gamma) from three lattice vectors."""
    a, b, c = cell
    return (vlen(a), vlen(b), vlen(c),
            angle(b, c), angle(a, c), angle(a, b))


# --------------------------------------------------------------------------
#  Parsing
# --------------------------------------------------------------------------
def _cell_to_ang_scale(unit):
    unit = unit.lower()
    if "bohr" in unit:
        return BOHR_TO_ANG
    if "alat" in unit:
        m = re.search(r"alat\s*=\s*([\d.]+)", unit)
        return float(m.group(1)) * BOHR_TO_ANG if m else 1.0
    return 1.0  # angstrom (or unitless)


def parse_final_structure(out):
    """Return {'cell', 'atoms', 'energy_ry'} from a finished vc-relax output,
    or None if it never reached 'Begin final coordinates'.

    cell  : three lattice vectors in angstrom
    atoms : list of (symbol, [f1, f2, f3]) in crystal (fractional) coordinates
    """
    if "Begin final coordinates" not in out:
        return None
    tail = out.split("Begin final coordinates", 1)[1]
    if "End final coordinates" in tail:
        tail = tail.split("End final coordinates", 1)[0]

    cm = re.search(r"(?i)CELL_PARAMETERS\s*\(([^)]*)\)", tail)
    if not cm:
        return None
    scale = _cell_to_ang_scale(cm.group(1))
    rows = tail[cm.end():].strip().splitlines()[:3]
    cell = [[float(x) * scale for x in r.split()[:3]] for r in rows]

    pm = re.search(r"(?i)ATOMIC_POSITIONS\s*\(([^)]*)\)", tail)
    if not pm:
        return None
    if "crystal" not in pm.group(1).lower():
        raise ValueError("relaxed ATOMIC_POSITIONS are not in crystal units "
                         "(this toolkit assumes crystal coordinates)")
    atoms = []
    for line in tail[pm.end():].strip().splitlines():
        parts = line.split()
        if len(parts) < 4 or not re.match(r"[A-Za-z]", parts[0]):
            break  # past the position rows
        atoms.append((parts[0], [float(parts[1]), float(parts[2]), float(parts[3])]))

    energies = re.findall(r"^!\s+total energy\s+=\s+(-?[\d.]+)\s+Ry", out, re.M)
    return {"cell": cell, "atoms": atoms,
            "energy_ry": float(energies[-1]) if energies else None}


# --------------------------------------------------------------------------
#  Surface energies (amendment 2026-12-17)
# --------------------------------------------------------------------------
def total_energy(out):
    """Last '!' total energy of a pw.x output, in Ry; None if there is none."""
    energies = re.findall(r"^!\s+total energy\s+=\s+(-?[\d.]+)\s+Ry", out, re.M)
    return float(energies[-1]) if energies else None


def surface_area(cell):
    """|a1 x a2| in A^2, for a slab with c along z (cell in A)."""
    a1, a2 = cell[0], cell[1]
    return abs(a1[0] * a2[1] - a1[1] * a2[0])


def surface_energy(e_slab, n_cation, n_anion, e_bulk_fu, mu_anion, area):
    """Surface energy in meV/A^2 of a slab whose two faces are alike, for a 1:1 compound (rocksalt).

    gamma = (E_slab - n_cation E_bulk - (n_anion - n_cation) mu_anion) / 2A. A stoichiometric slab does not depend
    on mu_anion; with extra anions they are priced at mu_anion, with extra cations at E_bulk - mu_anion.
    Energies in Ry (e_bulk_fu per formula unit), area in A^2."""
    return (e_slab - n_cation * e_bulk_fu - (n_anion - n_cation) * mu_anion) / (2 * area) * RY_TO_EV * 1000


def final_positions(out):
    """Atoms from the 'Begin final coordinates' block of a relax (fixed-cell) output, which has no cell:
    [(symbol, [f1, f2, f3]), ...] in crystal units; None if the block is missing."""
    if "Begin final coordinates" not in out:
        return None
    tail = out.split("Begin final coordinates", 1)[1].split("End final coordinates", 1)[0]
    pm = re.search(r"(?i)ATOMIC_POSITIONS\s*\(([^)]*)\)", tail)
    if not pm or "crystal" not in pm.group(1).lower():
        raise ValueError("final ATOMIC_POSITIONS missing or not in crystal units")
    atoms = []
    for line in tail[pm.end():].strip().splitlines():
        parts = line.split()
        if len(parts) < 4 or not re.match(r"[A-Za-z]", parts[0]):
            break
        atoms.append((parts[0], [float(parts[1]), float(parts[2]), float(parts[3])]))
    return atoms


def plane_shifts(start, final, c, n_planes):
    """Mean z shift (A) of each of the top n_planes, top first: [(species, shift), ...].

    start, final: [(symbol, [f1, f2, f3]), ...] in crystal units, same atom order; planes from the start positions."""
    order = sorted(range(len(start)), key=lambda i: start[i][1][2], reverse=True)
    planes = []
    for i in order:
        z = start[i][1][2] * c
        if not planes or planes[-1][0] - z > 0.5:
            if len(planes) == n_planes:
                break
            planes.append([z, start[i][0], []])
        planes[-1][2].append((final[i][1][2] - start[i][1][2]) * c)
    return [(species, sum(d) / len(d)) for _z, species, d in planes]
