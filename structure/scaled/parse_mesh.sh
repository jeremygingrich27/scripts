#!/usr/bin/env bash
# parse_mesh.sh — join a structural_mesh's mesh_index.dat with per-deck OUTCAR energies.
#
# Emits one row per deck: scales, lattice, volume, and the three VASP energies.
# energy(sigma->0) is the column to use when comparing across different SIGMA;
# raw TOTEN is not comparable between smearing widths.
#
# Usage: parse_mesh.sh [MESH_DIR]   (default: .)
#        writes MESH_DIR/mesh_energies.dat and echoes it

set -euo pipefail

MESH_DIR="${1:-.}"
IDX="$MESH_DIR/mesh_index.dat"
OUT="$MESH_DIR/mesh_energies.dat"

[[ -f "$IDX" ]] || { echo "ERROR: no mesh_index.dat in $MESH_DIR" >&2; exit 1; }

printf '# %-26s %8s %8s %12s %12s %14s %16s %16s %16s %10s\n' \
    dir a_scale c_scale a_Ang c_Ang volume_Ang3 E_free_eV E_sigma0_eV E_noentropy_eV status > "$OUT"

while read -r dir a_s c_s a_A b_A c_A vol; do
    [[ "$dir" == \#* || -z "${dir:-}" ]] && continue
    o="$MESH_DIR/$dir/OUTCAR"

    if [[ ! -f "$o" ]]; then
        status="NO_OUTCAR"; e_free="NA"; e_s0="NA"; e_ne="NA"
    else
        if grep -q "General timing" "$o"; then
            status="ok"
        elif grep -q "EDIFF is reached" "$o"; then
            status="scf_ok_no_timing"
        else
            status="UNCONVERGED"
        fi
        e_free=$(awk '/free  energy   TOTEN/{v=$5} END{print (v==""?"NA":v)}' "$o")
        e_s0=$(awk   '/energy\(sigma->0\)/{v=$NF}  END{print (v==""?"NA":v)}' "$o")
        e_ne=$(awk   '/energy  without entropy/{v=$4} END{print (v==""?"NA":v)}' "$o")
    fi

    printf '%-28s %8s %8s %12s %12s %14s %16s %16s %16s %10s\n' \
        "$dir" "$a_s" "$c_s" "$a_A" "$c_A" "$vol" "$e_free" "$e_s0" "$e_ne" "$status" >> "$OUT"
done < "$IDX"

cat "$OUT"
