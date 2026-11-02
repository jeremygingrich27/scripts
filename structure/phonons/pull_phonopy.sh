#!/usr/bin/env bash
# pull_phonopy.sh — copy the phonopy calculations down from TACC.
#
# Mirrors every <functional>/<order>/<branch>/phonopy_* directory under
# $WORK/tCuO/phonons_with_phonopy into a flat local tree:
#
#     <dest>/<functional>_<order>_<branch>/
#
# Brings everything except files above --max-size (default 200M), which keeps
# out CHGCAR/WAVECAR-class output if any is ever present.
#
# With FORCE_SETS and the conf files present you can re-run phonopy here:
#     phonopy band.conf ; phonopy mesh.conf
#
# Usage: pull_phonopy.sh [DEST] [--max-size SIZE]
#        DEST default: ~/Research/Thesis/tCuO/phonopy_results
#        SIZE default: 200M  (rsync syntax)

set -euo pipefail

DEST="$HOME/Research/Thesis/tCuO/phonopy_results"
MAXSIZE="200M"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --max-size) MAXSIZE="$2"; shift 2 ;;
        *)          DEST="$1";    shift   ;;
    esac
done
REMOTE="ls6"
ROOT='$WORK/tCuO/phonons_with_phonopy'

mkdir -p "$DEST"
mapfile -t DIRS < <(ssh "$REMOTE" "find $ROOT -maxdepth 4 -type d -name 'phonopy_*' | sort" 2>/dev/null)
(( ${#DIRS[@]} )) || { echo "no phonopy directories found on $REMOTE" >&2; exit 1; }

for w in "${DIRS[@]}"; do
    rel="${w#*/phonons_with_phonopy/}"          # f/order/branch/phonopy_DIM
    dim="${rel##*/}"; rel="${rel%/*}"           # strip the phonopy_DIM part
    IFS=/ read -r func order branch <<< "$rel"
    name="${func}_${order}_${branch#axially_}"
    [[ "$dim" == "phonopy_111" ]] || name="${name}_${dim#phonopy_}"

    out="$DEST/$name"
    mkdir -p "$out"
    rsync -a --info=none --max-size="$MAXSIZE" "$REMOTE:$w/" "$out/"
    printf '%-44s %s\n' "$name" "$(du -sh "$out" | cut -f1)"
done

echo
echo "pulled ${#DIRS[@]} calculations into $DEST"
