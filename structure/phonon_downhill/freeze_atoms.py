#!/usr/bin/env python3
"""Rewrite a POSCAR with every atom fixed (Selective dynamics, F F F).

The relax moves only c (a, b clamped by LATTICE_CONSTRAINTS); the atoms move only along
phonon patterns, in the scans (decided by Jeremy 2026-10-23).
VASP fixes FRACTIONAL coordinates, so the atoms' z positions scale with c.

usage: freeze_atoms.py POSCAR
"""
import sys
from dh_lib import read_poscar, write_poscar

path = sys.argv[1]
write_poscar(path, read_poscar(path), frozen=True)
