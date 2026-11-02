#!/usr/bin/env python3
"""Build the evolution folder of one downhill tree: one folder per branch, named by its mode chain.

  OUT/                                  round 0: the start structure
    round_0_start.POSCAR, summary.txt
    SM4_Pmma/                           scan along SM4 -> Pmma, and the round it leads to
      round_1_scan-min.POSCAR           the scan minimum (atoms moved along the phonon pattern only)
      round_1_relaxed.POSCAR            the same atoms after the c-only relax
      round_1.cif                       findsym (magnetic group)
      summary.txt
      SM4_Pmma__X2-_Cmcm/               the next scan from round 1, nested inside its parent
        ...

Files that do not exist yet (relax still running, ...) are skipped; summary.txt says what is missing.
Reads the local mirror written by fetch_trees.sh, never LS6 itself.

usage: build_evolution.py TREE_DIR QUEUE_TXT OUT_DIR
"""
import glob
import os
import shutil
import sys
import numpy as np
from dh_lib import read_poscar


def read(path):
    """File text without the trailing newline, or None if the file is missing."""
    if not os.path.exists(path):
        return None
    return open(path).read().strip()


def c_length(poscar):
    return np.linalg.norm(read_poscar(poscar)["lattice"][2])


def oszicar_energy(path):
    """Last F= in an OSZICAR (the same TOTEN scan.dat uses), or None."""
    e = None
    if os.path.exists(path):
        for line in open(path):
            if " F= " in line:
                e = float(line.split("F=")[1].split()[0])
    return e


def job_state(folder, queue):
    """'job N PENDING/RUNNING' if this folder's JOBID is still in the queue, else None."""
    jobid = read(folder + "/JOBID")
    if jobid in queue:
        return "job %s %s" % (jobid, queue[jobid])
    return None


def scan_minimum(scan, rnd):
    """Text line for the scan: the chosen minimum if the round exists, else the lowest point so far."""
    data = np.loadtxt(scan + "/scan.dat", ndmin=2) if os.path.exists(scan + "/scan.dat") else np.zeros((0, 3))
    if len(data) == 0:
        return "no finished scan points yet"
    e0 = data[0, 1]
    if rnd is None:
        i = np.argmin(data[:, 1])
        return "not found yet; lowest so far u = %.4f A, E - E(0) = %.1f meV (%d points)" % (
            data[i, 0], (data[i, 1] - e0) * 1000, len(data))
    point = read(rnd + "/SOURCE").replace("from ./", "")          # e.g. check_u_0.1132 or u_0.120
    u = float(point.split("u_")[-1])
    e = oszicar_energy(scan + "/" + point + "/OSZICAR")           # check point: from its OSZICAR
    if e is None:
        e = data[np.argmin(abs(data[:, 0] - u)), 1]               # grid point: from scan.dat
    return "u = %.4f A, E - E(0) = %.1f meV (%s)" % (u, (e - e0) * 1000, point)


def branch_state(scan, rnd, queue):
    """Where the branch is: STABLE / STOPPED / a queued job / waiting for advance."""
    for folder in [rnd, scan]:
        if folder is None:
            continue
        for name in ["STABLE", "STOPPED"]:
            if os.path.exists(folder + "/" + name):
                return "%s: %s" % (name, read(folder + "/" + name))
    if rnd is None:
        stage = "scanning"
    elif not os.path.exists(rnd + "/relax/CONTCAR_final"):
        stage = "relaxing c"
    elif not os.path.exists(rnd + "/phonons/SOFT_MODES"):
        stage = "phonons"
    else:
        stage = "phonons done"
    for folder in [rnd, scan]:
        if folder is not None and job_state(folder, queue):
            return "%s (%s)" % (stage, job_state(folder, queue))
    return "%s (nothing queued: run advance)" % stage


def round_lines(rnd, n, out):
    """Copy the round's structures + .cif into out; return its summary lines."""
    lines = []
    shutil.copy(rnd + "/POSCAR", "%s/round_%d_scan-min.POSCAR" % (out, n))
    c0 = c_length(rnd + "/POSCAR")
    if os.path.exists(rnd + "/relax/CONTCAR_final"):
        shutil.copy(rnd + "/relax/CONTCAR_final", "%s/round_%d_relaxed.POSCAR" % (out, n))
        lines.append("c:              %.5f A (scan minimum) -> %.5f A (relaxed)" % (c0, c_length(rnd + "/relax/CONTCAR_final")))
    else:
        lines.append("c:              %.5f A (scan minimum); relax not finished" % c0)
    if os.path.exists(rnd + "/symmetry/findsym.cif"):
        shutil.copy(rnd + "/symmetry/findsym.cif", "%s/round_%d.cif" % (out, n))
    group = read(rnd + "/symmetry/GROUP")
    lines.append("magnetic group: " + (group.replace("\n", "; ") if group else "findsym not run yet"))
    lines += phonon_lines(rnd)
    return lines


def phonon_lines(rnd):
    """Lowest unstable multiplet and its directions, from the round's phonons."""
    soft = read(rnd + "/phonons/SOFT_MODES")
    if soft is None:
        return ["lowest mode:    phonons not done yet"]
    lines = []
    if soft.startswith("UNSTABLE"):
        words = soft.split()
        lines.append("lowest mode:    %s THz (%s-fold multiplet)" % (words[2], words[1]))
    else:
        lines.append("lowest mode:    " + soft)
    directions = read(rnd + "/phonons/directions.txt")
    if directions:
        lines.append("directions:")
        lines += ["  " + d for d in directions.splitlines()]
    return lines


def write_summary(out, lines):
    open(out + "/summary.txt", "w").write("\n".join(lines) + "\n")


def do_scan(scan, parent_chain, parent_out, n, queue):
    """One branch: the scan from round n-1 and the round n it led to; then recurse into its scans."""
    mode = os.path.basename(scan).replace("scan_", "", 1)
    chain = parent_chain + "__" + mode if parent_chain else mode
    out = parent_out + "/" + chain
    os.makedirs(out, exist_ok=True)

    rounds = glob.glob(scan + "/round_*")
    rnd = rounds[0] if rounds else None

    lines = ["branch:         " + chain,
             "round:          %d" % n,
             "state:          " + branch_state(scan, rnd, queue),
             "scan minimum:   " + scan_minimum(scan, rnd)]
    if rnd is not None:
        lines += round_lines(rnd, n, out)
    write_summary(out, lines)

    if rnd is not None:
        for next_scan in sorted(glob.glob(rnd + "/scan_*")):
            do_scan(next_scan, chain, out, n + 1, queue)


# ---------------------------------------------------------------- main
tree, queue_file, out = sys.argv[1], sys.argv[2], sys.argv[3]

queue = {}
for line in open(queue_file):
    jobid, state = line.split()
    queue[jobid] = state

os.makedirs(out, exist_ok=True)
start = tree + "/round_0"
shutil.copy(start + "/POSCAR", out + "/round_0_start.POSCAR")
lines = ["branch:         start (%s)" % os.path.basename(tree.rstrip("/")),
         "round:          0",
         "c:              %.5f A" % c_length(start + "/POSCAR")]
lines += phonon_lines(start)
write_summary(out, lines)

for scan in sorted(glob.glob(start + "/scan_*")):
    do_scan(scan, "", out, 1, queue)
