#!/usr/bin/env bash
# Fetch the LS6 downhill trees and rebuild the local evolution folder (one folder per branch).
#
# usage: evolution.sh OUT_DIR
#   OUT_DIR/.mirror/        what fetch_trees.sh copied (same layout as LS6)
#   OUT_DIR/<tree>/         what build_evolution.py made from it
DH=$(dirname "$(readlink -f "$0")")
out=$1

"$DH/fetch_trees.sh" "$out/.mirror" || { echo "fetch from LS6 failed"; exit 1; }

for tree in "$out"/.mirror/downhill/pbe_*/; do
    name=$(basename "$tree")
    python3 "$DH/build_evolution.py" "$tree" "$out/.mirror/queue.txt" "$out/$name" && echo "built $out/$name"
done
