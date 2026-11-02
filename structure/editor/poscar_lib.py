"""poscar_lib.py — shared POSCAR helpers for the editor scripts.

Import as `import poscar_lib as pl` (the editor/ directory is on sys.path when a
script there is run directly). numpy is imported lazily so the pure text helpers
work even where numpy is unavailable.
"""
from pathlib import Path


def read_poscar(fname):
    """Return the POSCAR lines, keeping line endings."""
    return Path(fname).read_text().splitlines(keepends=True)


def write_poscar(fname, lines):
    Path(fname).write_text("".join(lines))


def _scale_factors(line):
    """Line 2 of a POSCAR: one universal factor, or three per-axis factors
    (the VASP >= 6 form written by change_scaling_factors.py). Returns a length-3
    array so it can multiply the lattice vectors row-wise."""
    import numpy as np
    vals = [float(x) for x in line.split()[:3]]
    return np.array(vals if len(vals) == 3 else vals[:1] * 3)


def scale_lattice(lines, factors):
    """Scale lattice vectors (lines 3-5) by per-axis factors; returns lines."""
    factors = [float(f) for f in factors]
    for i in range(3):
        vec = [float(x) for x in lines[i + 2].split()]
        lines[i + 2] = "  " + "  ".join(f"{x * factors[i]:.16f}" for x in vec) + "\n"
    return lines


def fmt_tag(factors):
    """Filename-friendly tag, e.g. [1, 1, 0.98] -> '1_1_0.98'."""
    parts = []
    for f in factors:
        s = f"{float(f):.3f}"
        parts.append(s.rstrip("0").rstrip(".") if "." in s else s)
    return "_".join(parts)


def lattice_vectors(fname):
    """Return the 3x3 lattice (Å), including the global scale factor (line 2)."""
    import numpy as np
    lines = Path(fname).read_text().splitlines()
    scale = _scale_factors(lines[1])
    cell = np.array([[float(x) for x in lines[i].split()[:3]] for i in (2, 3, 4)])
    return cell * scale[:, None]


def lattice_lengths(fname):
    import numpy as np
    return np.linalg.norm(lattice_vectors(fname), axis=1)


def cell_volume(fname):
    import numpy as np
    a, b, c = lattice_vectors(fname)
    return abs(np.dot(a, np.cross(b, c)))


def read_structure(fname):
    """Parse a POSCAR into a dict: comment, cell (3x3 Å), species, counts,
    frac (N x 3 fractional). The global scale factor is folded into `cell`, and
    Cartesian input is converted to fractional, so `frac` is always Direct.
    Selective dynamics flags are dropped (nothing here uses them).
    """
    import numpy as np
    lines = Path(fname).read_text().splitlines()
    scale = _scale_factors(lines[1])
    cell = np.array([[float(x) for x in lines[i].split()[:3]] for i in (2, 3, 4)]) * scale[:, None]
    species = lines[5].split()
    counts = [int(n) for n in lines[6].split()]
    i = 7
    if lines[i].strip()[:1].upper() == "S":   # selective dynamics
        i += 1
    cartesian = lines[i].strip()[:1].upper() in ("C", "K")
    i += 1
    n = sum(counts)
    pos = np.array([[float(x) for x in lines[i + j].split()[:3]] for j in range(n)])
    if cartesian:
        pos = pos @ np.linalg.inv(cell)
    return {"comment": lines[0], "cell": cell, "species": species,
            "counts": counts, "frac": pos}


def write_structure(fname, st):
    """Write a structure dict (see read_structure) as a Direct POSCAR."""
    out = [st["comment"].rstrip(), "   1.00000000000000"]
    out += ["  " + "  ".join(f"{x:.16f}" for x in v) for v in st["cell"]]
    out += ["   " + "   ".join(st["species"]),
            "   " + "   ".join(str(c) for c in st["counts"]), "Direct"]
    out += ["  " + "  ".join(f"{x:.16f}" for x in p) for p in st["frac"]]
    Path(fname).write_text("\n".join(out) + "\n")


# ---------------------------------------------------------------------------
# Tetragonal helpers.
#
# A relaxation seeded from a CONTCAR usually carries small off-diagonal terms
# and an a/b split left over from an unconstrained (ISYM=0) parent -- typically
# 1e-4 Angstrom. That is numerically tiny but not harmless: symmetry finders
# (phonopy, spglib, VASP's own ISYM analysis) work to a tolerance, and a cell
# that is a-few-1e-4 off square can be classified orthorhombic or monoclinic
# instead of tetragonal, changing the space group and the displacement count.
# Seed from an exactly tetragonal cell, then check whether the relaxation drifts
# back off it -- drift is a physical result, leftover noise is not.
# ---------------------------------------------------------------------------

def tetragonal_deviation(cell):
    """How far a 3x3 cell (Å) is from perfectly tetragonal.

    Returns a dict: a, b, c lengths; ab_split = |a|-|b|; max_offdiag = largest
    off-diagonal element in Å; alpha/beta/gamma deviations from 90 degrees;
    and `worst`, the largest length-scale deviation in Å.
    """
    import numpy as np
    cell = np.asarray(cell, dtype=float)
    a, b, c = (float(np.linalg.norm(v)) for v in cell)

    offdiag = float(max(abs(cell[i, j]) for i in range(3) for j in range(3) if i != j))

    def ang(u, v):
        cosv = float(np.dot(u, v) / (np.linalg.norm(u) * np.linalg.norm(v)))
        return float(np.degrees(np.arccos(max(-1.0, min(1.0, cosv)))))

    alpha, beta, gamma = ang(cell[1], cell[2]), ang(cell[0], cell[2]), ang(cell[0], cell[1])
    return {"a": a, "b": b, "c": c,
            "ab_split": a - b,
            "max_offdiag": offdiag,
            "d_alpha": alpha - 90.0, "d_beta": beta - 90.0, "d_gamma": gamma - 90.0,
            "worst": max(abs(a - b), offdiag)}


def tetragonalize_cell(cell):
    """Nearest perfectly tetragonal cell: diag(a, a, c) with a the mean of the
    two in-plane lengths and c the third length. Returns (new_cell, deviation)
    where deviation is the tetragonal_deviation of the ORIGINAL cell."""
    import numpy as np
    cell = np.asarray(cell, dtype=float)
    dev = tetragonal_deviation(cell)
    a = 0.5 * (dev["a"] + dev["b"])
    return np.diag([a, a, dev["c"]]), dev


def tetragonalize(st):
    """Force a structure dict (see read_structure) onto an exactly tetragonal
    cell, keeping fractional coordinates. Returns (structure, deviation)."""
    new_cell, dev = tetragonalize_cell(st["cell"])
    out = dict(st)
    out["cell"] = new_cell
    return out, dev


def format_deviation(dev, indent=""):
    """One-block human summary of a tetragonal_deviation dict."""
    return "\n".join([
        f"{indent}a = {dev['a']:.10f}   b = {dev['b']:.10f}   c = {dev['c']:.10f}",
        f"{indent}|a|-|b|      = {dev['ab_split']:+.3e} Ang",
        f"{indent}max offdiag  = {dev['max_offdiag']:.3e} Ang",
        f"{indent}alpha-90     = {dev['d_alpha']:+.3e} deg",
        f"{indent}beta -90     = {dev['d_beta']:+.3e} deg",
        f"{indent}gamma-90     = {dev['d_gamma']:+.3e} deg",
        f"{indent}worst        = {dev['worst']:.3e} Ang",
    ])
