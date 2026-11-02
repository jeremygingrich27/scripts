#!/usr/bin/env bash
# link_seeds.sh — make the seed of every phonopy structure obvious.
#
# Reads the "source" line each leaf's PROVENANCE.txt already records, then:
#   - drops a SEED symlink in the leaf pointing at that relaxation directory,
#     so "ls -l" tells you where the structure came from
#   - writes SEEDS.txt at the tree root: one line per structure
#
# Re-run it whenever a structure is added.
#
# Usage: link_seeds.sh [TREE]    (default: $WORK/tCuO/phonons_with_phonopy)

set -uo pipefail
TREE="${1:-$WORK/tCuO/phonons_with_phonopy}"
INDEX="$TREE/SEEDS.txt"

{
    echo "Seed structure for every phonopy calculation under this tree."
    echo "Regenerate with: link_seeds.sh"
    echo "Each leaf also holds a SEED symlink to the same directory."
    echo
    printf '%-42s %s\n' "STRUCTURE" "SEEDED FROM (\$WORK/...)"
    printf '%-42s %s\n' "$(printf '%.0s-' {1..42})" "$(printf '%.0s-' {1..60})"
} > "$INDEX"

n=0
for d in $(find "$TREE" -mindepth 3 -maxdepth 3 -type d | sort); do
    leaf="${d#$TREE/}"
    src=$(sed -n 's/^source *: //p' "$d/PROVENANCE.txt" 2>/dev/null | head -1)
    if [[ -z "$src" ]]; then
        printf '%-42s %s\n' "$leaf" "(no structure yet)" >> "$INDEX"
        continue
    fi
    abs="$WORK/$src"
    ln -sfn "$abs" "$d/SEED"
    printf '%-42s %s\n' "$leaf" "$src" >> "$INDEX"
    n=$((n + 1))
done

echo "wrote $INDEX  ($n SEED symlinks)"
