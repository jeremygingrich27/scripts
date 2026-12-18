#!/usr/bin/env bash
# Copy the small record files of the LS6 downhill trees into a local mirror (one rsync, one ssh).
# Only what build_evolution.py reads: structures, findsym .cif + group, scan energies, mode lists,
# branch state files, check-point OSZICARs (the minimum's energy is not in scan.dat). No VASP outputs, no CHGCARs.
#
# usage: fetch_trees.sh MIRROR_DIR
#   MIRROR_DIR gets downhill/<tree>/... (same layout as on LS6) and queue.txt (squeue: jobid state)

mirror=$1
remote=/work/10117/jerging27/ls6/tCuO/phonon_structure_optimization/downhill/   # $WORK (rsync does not expand remote variables)
mkdir -p "$mirror/downhill"

rsync -r -m \
    --exclude='starts/' --exclude='inputs/' --exclude='u_*/' --exclude='disp-*/' \
    --exclude='relax/r*/' --exclude='killed-*/' --exclude='ions-free_*/' --exclude='failed_*/' \
    --include='*/' \
    --include='POSCAR' --include='SOURCE' --include='STABLE' --include='STOPPED' --include='JOBID' \
    --include='CONTCAR_final' --include='findsym.cif' --include='GROUP' \
    --include='SOFT_MODES' --include='directions.txt' --include='scan.dat' \
    --include='check_u_*/OSZICAR' \
    --exclude='*' \
    -e "ssh -o ProxyCommand=false" "ls6:$remote" "$mirror/downhill/"

ssh -o ProxyCommand=false ls6 'squeue -h -u $USER -o "%i %T"' > "$mirror/queue.txt"
