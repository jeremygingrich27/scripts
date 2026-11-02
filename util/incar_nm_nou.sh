#!/usr/bin/env bash
# incar_nm_nou.sh — write the non-magnetic, no-U variant of a magnetic +U INCAR.
#
# Applies the transform documented in $WORK/tCuO/nonmagnetic_noU (HANDOFF.md):
#   ISPIN = 2            -> 1        no magnetism
#   MAGMOM               dropped     nothing left to order
#   LDAU LDAUTYPE LDAUL
#   LDAUU LDAUJ LDAUPRINT dropped    no Hubbard U
#   LMAXMIX              dropped     only needed to mix the +U occupancy matrix
#   AMIX BMIX AMIX_MAG
#   BMIX_MAG             dropped     tuned for the AFII+U convergence problem
#   ICHARG               -> 2        a spin-polarised +U CHGCAR is the wrong seed
#   LORBIT               dropped     the per-ion magnetisation table is
#                                    meaningless without spin, and PROCAR is
#                                    large. --keep-lorbit overrides.
# Everything else (ENCUT, PREC, GGA, NCORE, ...) is carried through untouched,
# so the functional and cutoff always follow the parent INCAR.
#
# With --variant it also applies the SCF-variant settings and the IBRION rule
# from lib/vasp_variants.sh -- the same table structure/make_run.sh uses, so
# an INCAR transformed here and one generated there agree tag for tag.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
source "${SCRIPT_DIR}/../lib/slurm_defaults.sh"
source "${SCRIPT_DIR}/../lib/vasp_variants.sh"

IN="INCAR"; OUT="INCAR.nm_noU"
SIGMA=""; EDIFF=""; LCHARG=""; DROP_LORBIT=1; SYSTEM=""
VARIANT=""; IBRION=""; IBRION_REASON=""

usage() {
    cat <<USAGE
Usage: $(basename "$0") [options]

Writes the non-magnetic, no-U variant of a magnetic +U INCAR.

Options:
  -i, --in FILE      source INCAR                    (default: ${IN})
  -o, --out FILE     output file                     (default: ${OUT})
      --variant NAME apply an SCF variant: ${VASP_VARIANTS}
                     sets SIGMA and EDIFF, and for a relaxation sets IBRION by
                     the shared rule in lib/vasp_variants.sh
      --ibrion N     force IBRION (overrides the rule)
      --sigma X      override SIGMA (metals want a wider smearing, e.g. 0.10)
      --ediff X      override EDIFF (e.g. 1E-7)
      --lcharg VAL   set LCHARG (.TRUE./.FALSE.)
      --keep-lorbit  keep LORBIT from the parent (writes PROCAR)
      --no-lorbit    drop LORBIT -- now the default, kept as a no-op alias
      --system TEXT  replace the SYSTEM line
  -h, --help         show this help and exit
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -i|--in)     IN="${2:?--in needs a value}";     shift 2 ;;
        --variant)   VARIANT="${2:?--variant needs a value}"; shift 2 ;;
        --ibrion)    IBRION="${2:?--ibrion needs a value}";   shift 2 ;;
        -o|--out)    OUT="${2:?--out needs a value}";   shift 2 ;;
        --sigma)     SIGMA="${2:?--sigma needs a value}";  shift 2 ;;
        --ediff)     EDIFF="${2:?--ediff needs a value}";  shift 2 ;;
        --lcharg)    LCHARG="${2:?--lcharg needs a value}"; shift 2 ;;
        --no-lorbit)   DROP_LORBIT=1; shift ;;
        --keep-lorbit) DROP_LORBIT=0; shift ;;
        --system)    SYSTEM="${2:?--system needs a value}"; shift 2 ;;
        -h|--help)   usage; exit 0 ;;
        *) echo "ERROR: unknown option '$1'" >&2; usage >&2; exit 1 ;;
    esac
done

need_file "$IN" "source INCAR"

# --variant fills SIGMA/EDIFF (explicit --sigma/--ediff still win) and, for a
# relaxation, picks IBRION. The output is non-magnetic no-U by construction, so
# the order argument to relax_ibrion is always nomag_noU.
if [[ -n "$VARIANT" ]]; then
    variant_valid "$VARIANT" || die "--variant must be one of: ${VASP_VARIANTS}"
    [[ -n "$SIGMA" ]] || SIGMA="$(variant_sigma "$VARIANT")"
    [[ -n "$EDIFF" ]] || EDIFF="$(variant_ediff "$VARIANT")"

    # A relaxation is an INCAR whose NSW is greater than zero. A static run has
    # no line search, so the IBRION rule does not apply to it.
    # sed, not awk: NSW may carry a trailing comment, and (( nsw > 0 )) on
    # "40 # comment" is a syntax error rather than a false test.
    nsw=$(sed -n 's/^[[:space:]]*NSW[[:space:]]*=[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$IN" | head -1)
    if [[ -n "${nsw:-}" ]] && (( nsw > 0 )) && [[ -z "$IBRION" ]]; then
        IFS=$'\t' read -r IBRION IBRION_REASON < <(relax_ibrion nomag_noU "$VARIANT")
    fi
fi
# if/fi, not "[[ ... ]] && x=y": as a standalone statement the latter returns
# non-zero when the test fails and kills the script under set -e.
if [[ -n "$IBRION" && -z "$IBRION_REASON" ]]; then
    IBRION_REASON="forced with --ibrion"
fi

awk -v sigma="$SIGMA" -v ediff="$EDIFF" -v lcharg="$LCHARG" \
    -v drop_lorbit="$DROP_LORBIT" -v sysname="$SYSTEM" \
    -v ibrion="$IBRION" -v ibrion_reason="$IBRION_REASON" -v variant="$VARIANT" '
function tag(line,   t) { t=line; sub(/[ \t]*=.*/, "", t); gsub(/^[ \t]+|[ \t]+$/, "", t); return t }
BEGIN { split("MAGMOM LDAU LDAUTYPE LDAUL LDAUU LDAUJ LDAUPRINT LMAXMIX AMIX BMIX AMIX_MAG BMIX_MAG", d, " ")
        for (i in d) drop[d[i]] = 1 }
{
    t = tag($0)
    if (t in drop)                       { skipped[t] = 1; next }
    if (drop_lorbit && t == "LORBIT")    { skipped[t] = 1; next }
    # the comment line introducing the MAGMOM block goes with it
    if ($0 ~ /^#.*ordering; one value per ion/) next
    if (t == "SYSTEM" && sysname != "")   { printf "SYSTEM      = %s\n", sysname; next }
    if (t == "ISPIN")                    { print "ISPIN       = 1"; next }
    if (t == "ICHARG")                   { print "ICHARG      = 2"; next }
    if (t == "SIGMA"  && sigma  != "")   { printf "SIGMA       = %s\n", sigma;  next }
    if (t == "EDIFF"  && ediff  != "")   { printf "EDIFF       = %s\n", ediff;  next }
    if (t == "LCHARG" && lcharg != "")   { printf "LCHARG      = %s\n", lcharg; next }
    if (t == "IBRION" && ibrion != "")   { printf "IBRION      = %s\n", ibrion; changed_ibrion = 1; next }
    print
}
END {
    printf "\n# ---------------------------------------------------------------------------\n"
    printf "# Non-magnetic, no-U variant written by incar_nm_nou.sh.\n"
    printf "# Removed: "
    n = 0
    for (k in skipped) { printf "%s%s", (n++ ? " " : ""), k }
    printf "\n# ISPIN -> 1 (no magnetism); ICHARG -> 2 (cold start: the +U CHGCAR is\n"
    printf "# spin-polarised and is the wrong seed here).\n"
    if (variant != "") printf "# Variant: %s (lib/vasp_variants.sh).\n", variant
    if (sigma  != "") printf "# SIGMA -> %s (metallic without U: needs the wider smearing).\n", sigma
    if (ediff  != "") printf "# EDIFF -> %s\n", ediff
    if (lcharg != "") printf "# LCHARG -> %s\n", lcharg
    if (drop_lorbit) printf "# LORBIT dropped: no spin, so no magnetisation table; PROCAR is large.\n"
    if (changed_ibrion) printf "# IBRION -> %s -- %s\n", ibrion, ibrion_reason
    printf "# Unchanged: functional, ENCUT, PREC, k-mesh coupling, NCORE and the rest.\n"
    printf "# ---------------------------------------------------------------------------\n"
}' "$IN" > "$OUT"

echo "Wrote ${OUT} (from ${IN})"
