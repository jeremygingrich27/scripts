#!/usr/bin/env bash
# make_run.sh — build one VASP run directory from a relaxed structure.
#
# Replaces the hand-assembly that produced the tCuO trees: it fixes the
# directory naming, composes the INCAR from the structure's magnetic order /
# functional / SCF variant, and writes a jobscript through the shared header
# (so the slow-node guard and node exclusions come for free).
#
# Layout produced, matching phonons_with_phonopy/:
#     <root>/<functional>/<order>/<branch>/<calc>_<variant>/
# holding POSCAR INCAR KPOINTS POTCAR jobscript PROVENANCE.txt
#
# Usage:
#   make_run.sh --structure FILE --functional pbe|pbesol \
#               --order AFII|AF4|nomag_noU --branch compressed|elongated \
#               [--variant sigma005_e8|sigma010_e7] [--calc relax|static] ...

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
source "${SCRIPT_DIR}/../lib/slurm_defaults.sh"
source "${SCRIPT_DIR}/../lib/vasp_variants.sh"
TEMPLATES="${SCRIPT_DIR}/../lib/run_templates"

STRUCTURE=""; FUNCTIONAL=""; ORDER=""; BRANCH=""
VARIANT="sigma005_e8"; CALC="relax"
ROOT="${MAKE_RUN_ROOT:-${WORK:-$PWD}/tCuO/runs}"
POTCAR_SRC="${MAKE_RUN_POTCAR:-${WORK:-}/tCuO/relax/runs/AFII_PBE_Cu_pv/POTCAR}"
CHGCAR_SRC=""; NAME=""; TIME="${VASP_TIME}"; SUBMIT=0; YES=0; DRYRUN=0
TETRAGONAL=1; SNAP=4

usage() {
    cat <<USAGE
Usage: $(basename "$0") --structure FILE --functional F --order O --branch B [options]

Required:
      --structure FILE   POSCAR/CONTCAR to seed the run from
      --functional NAME  pbe | pbesol
      --order NAME       AFII | AF4 | nomag_noU
      --branch NAME      compressed | elongated   (written as axially_<name>)

Options:
      --variant NAME     sigma005_e8 | sigma010_e7   (default: ${VARIANT})
      --calc NAME        relax | static              (default: ${CALC})
      --root DIR         tree root                   (default: ${ROOT})
      --potcar FILE      POTCAR to copy              (default: the Cu_pv one)
      --chgcar FILE      seed charge density; sets ICHARG=1
      --no-tetragonal    do NOT force the seed onto an exactly tetragonal cell
                         (default is to force it -- see below)
      --snap DENOM       snap fractional coords to multiples of 1/DENOM
                         (default: ${SNAP}; 0 disables)
      --name NAME        SLURM job name              (default: derived)
      --time HH:MM:SS    walltime                    (default: ${TIME})
      --submit           sbatch it once written
  -y, --yes              overwrite an existing run directory without asking
  -n, --dry-run          print what would be written, write nothing
  -h, --help             show this help

SCF variants and the IBRION rule live in lib/vasp_variants.sh, shared with
util/incar_nm_nou.sh. Currently: ${VASP_VARIANTS}.

The seed is cleaned up by default, in two steps, both recorded in
PROVENANCE.txt so a later drift is distinguishable from inherited noise:

  cell   forced exactly tetragonal. A CONTCAR from an unconstrained parent
         carries ~1e-4 Ang of off-diagonal shear, enough for a symmetry finder
         working to a tolerance to call it monoclinic instead of tetragonal.

  ions   fractional coordinates snapped to multiples of 1/4. The ideal t-CuO
         64-atom cell sits on quarters exactly; relaxations leave ~1e-4 of
         scatter, which dropped AF4 compressed from I4/mmm to Pmmn at every
         symprec below 1e-2. Snapping restored I4/mmm and made all structures
         agree with the reference POSCAR row for row.
         tetragonalize.py REFUSES to snap if any coordinate is more than 1e-2
         from its target, so a real distortion is not silently erased.

Disable with --no-tetragonal and/or --snap 0. Check a finished run with:
    structure/editor/tetragonalize.py CONTCAR --check --reference POSCAR
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --structure)  STRUCTURE="$2";  shift 2 ;;
        --functional) FUNCTIONAL="$2"; shift 2 ;;
        --order)      ORDER="$2";      shift 2 ;;
        --branch)     BRANCH="$2";     shift 2 ;;
        --variant)    VARIANT="$2";    shift 2 ;;
        --calc)       CALC="$2";       shift 2 ;;
        --root)       ROOT="$2";       shift 2 ;;
        --potcar)     POTCAR_SRC="$2"; shift 2 ;;
        --chgcar)     CHGCAR_SRC="$2"; shift 2 ;;
        --no-tetragonal) TETRAGONAL=0;  shift   ;;
        --snap)       SNAP="$2";       shift 2 ;;
        --name)       NAME="$2";       shift 2 ;;
        --time)       TIME="$2";       shift 2 ;;
        --submit)     SUBMIT=1;        shift   ;;
        -y|--yes)     YES=1;           shift   ;;
        -n|--dry-run) DRYRUN=1;        shift   ;;
        -h|--help)    usage; exit 0    ;;
        *) die "unknown option: $1 (try --help)" ;;
    esac
done

[[ -n "$STRUCTURE"  ]] || die "--structure is required"
[[ -n "$FUNCTIONAL" ]] || die "--functional is required"
[[ -n "$ORDER"      ]] || die "--order is required"
[[ -n "$BRANCH"     ]] || die "--branch is required"
need_file "$STRUCTURE" "Structure"

case "$FUNCTIONAL" in pbe) GGA=PE ;; pbesol) GGA=PS ;; *) die "--functional must be pbe or pbesol" ;; esac
case "$ORDER" in AFII|AF4|nomag_noU) ;; *) die "--order must be AFII, AF4 or nomag_noU" ;; esac
case "$BRANCH" in compressed|elongated) ;; *) die "--branch must be compressed or elongated" ;; esac
case "$CALC"   in relax|static) ;; *) die "--calc must be relax or static" ;; esac
variant_valid "$VARIANT" || die "--variant must be one of: ${VASP_VARIANTS}"
SIGMA="$(variant_sigma "$VARIANT")"
EDIFF="$(variant_ediff "$VARIANT")"

# IBRION comes from lib/vasp_variants.sh so this script and incar_nm_nou.sh
# cannot drift. Recorded in PROVENANCE.txt so the reason travels with the run.
IFS=$'\t' read -r IBRION IBRION_REASON < <(relax_ibrion "$ORDER" "$VARIANT")

MAGNETIC=1; [[ "$ORDER" == nomag_noU ]] && MAGNETIC=0
ICHARG=2; [[ -n "$CHGCAR_SRC" ]] && ICHARG=1

DEST="${ROOT}/${FUNCTIONAL}/${ORDER}/axially_${BRANCH}/${CALC}_${VARIANT}"
[[ -n "$NAME" ]] || NAME="${FUNCTIONAL}_${ORDER}_${BRANCH:0:4}_${CALC}_${VARIANT}"

cat <<SUMMARY
structure  : ${STRUCTURE}
functional : ${FUNCTIONAL}  (GGA = ${GGA})
order      : ${ORDER}  $( ((MAGNETIC)) && echo "(ISPIN 2, +U)" || echo "(ISPIN 1, no U)" )
branch     : axially_${BRANCH}
variant    : ${VARIANT}  (SIGMA ${SIGMA}, EDIFF ${EDIFF})
calc       : ${CALC}  (IBRION ${IBRION} -- ${IBRION_REASON})
ICHARG     : ${ICHARG}$( [[ -n "$CHGCAR_SRC" ]] && echo "  (seeded from ${CHGCAR_SRC})" )
destination: ${DEST}
job name   : ${NAME}   walltime ${TIME}
SUMMARY

(( DRYRUN )) && { echo; echo "(dry run: nothing written)"; exit 0; }

if [[ -d "$DEST" ]] && ! (( YES )); then
    confirm "Destination exists. Overwrite its inputs?" || die "aborted"
fi
mkdir -p "$DEST"

cp "$STRUCTURE" "$DEST/POSCAR"
TETRA_REPORT="not applied (--no-tetragonal)"
if (( TETRAGONAL )); then
    snap_args=()
    (( SNAP > 0 )) && snap_args=(--snap "$SNAP")
    TETRA_REPORT="$(python3 "${SCRIPT_DIR}/editor/tetragonalize.py" "$DEST/POSCAR" "${snap_args[@]}")" \
        || die "tetragonalize.py refused the seed (see message above) -- pass --snap 0 to keep the coordinates as they are"
    echo "$TETRA_REPORT"
fi
cp "$TEMPLATES/KPOINTS" "$DEST/KPOINTS"
need_file "$POTCAR_SRC" "POTCAR"
cp "$POTCAR_SRC" "$DEST/POTCAR"
[[ -n "$CHGCAR_SRC" ]] && { need_file "$CHGCAR_SRC" "CHGCAR"; cp "$CHGCAR_SRC" "$DEST/CHGCAR"; }

# ---- INCAR ------------------------------------------------------------------
{
cat <<INC
SYSTEM      = t-CuO ${FUNCTIONAL} Cu_pv ${ORDER} axially_${BRANCH}: ${CALC}, ${VARIANT}
ISTART      = 0
ICHARG      = ${ICHARG}
PREC        = Accurate
NSIM        = 4
ENCUT       = 700
NELM        = 200
ISMEAR      = 0
SIGMA       = ${SIGMA}
EDIFF       = ${EDIFF}
LASPH       = .TRUE.
GGA         = ${GGA}
GGA_COMPAT  = .FALSE.
VOSKOWN     = 1
ISYM        = 2

LWAVE       = .FALSE.
LCHARG      = .TRUE.

# Parallelisation only; does not affect results. MUST be set: VASP does not
# echo NCORE into vasprun.xml, so it is invisible to a tag-by-tag diff, and
# leaving it at 1 gives 128-way band parallelism at ~3.3x the runtime.
NCORE       = 16
INC

if (( MAGNETIC )); then
cat <<INC

ISPIN       = 2
LMAXMIX     = 4
LORBIT      = 11

# ${ORDER} ordering; one value per ion in POSCAR order (32 Cu, then 32 O).
MAGMOM = $(<"$TEMPLATES/magmom_${ORDER}.txt")

AMIX        = 0.2
BMIX        = 0.0001
AMIX_MAG    = 0.6
BMIX_MAG    = 0.001

LDAU        = .TRUE.
LDAUTYPE    = 2
LDAUL       = 2 -1
LDAUU       = 7.00 0
LDAUJ       = 0 0
LDAUPRINT   = 1
INC
else
cat <<INC

# Non-magnetic, no-U. ICHARG=2 is deliberate: a spin-polarised +U CHGCAR is
# the wrong seed here.
ISPIN       = 1
INC
fi

if [[ "$CALC" == relax ]]; then
cat <<INC

# ${IBRION_REASON}
IBRION      = ${IBRION}
ISIF        = 3
NSW         = 40
POTIM       = 0.3
EDIFFG      = -1E-3
INC
else
cat <<INC

IBRION      = -1
NSW         = 0
INC
fi
} > "$DEST/INCAR"

# ---- jobscript --------------------------------------------------------------
{
    vasp_slurm_header "$NAME" "$VASP_NODES" "$VASP_CORES" "$VASP_QUEUE" "$TIME" "$VASP_ACCOUNT" "jobscript"
    if [[ "$CALC" == relax ]]; then
        cat <<'BODY'

# Iterate VASP until POSCAR ~ CONTCAR. Relaxing at fixed ENCUT biases the
# volume, so one pass is not enough. --no-kpoints holds the k-mesh fixed as the
# cell moves, keeping energies comparable with the static runs.
cd "$VASP_RUN_ROOT" || exit 1
bash ~/scripts/structure/relax/repeat_relax.sh --no-kpoints
BODY
    else
        cat <<'BODY'

cd "$VASP_RUN_ROOT" || exit 1
ibrun "$VASP"
BODY
    fi
} > "$DEST/jobscript"
chmod +x "$DEST/jobscript"

# ---- provenance -------------------------------------------------------------
{
    echo "generated  : $(date -Iseconds) by $(basename "$0")"
    echo "structure  : $(readlink -f "$STRUCTURE")"
    echo "  md5      : $(md5sum "$STRUCTURE" | cut -d' ' -f1)"
    awk 'NR==3{printf "  a        : %.6f\n",$1} NR==4{printf "  b        : %.6f\n",$2} NR==5{printf "  c        : %.6f\n",$3}' "$STRUCTURE"
    echo "functional : ${FUNCTIONAL}  (GGA = ${GGA})"
    echo "order      : ${ORDER}"
    echo "branch     : axially_${BRANCH}"
    echo "variant    : ${VARIANT}  (SIGMA ${SIGMA}, EDIFF ${EDIFF})"
    echo "calc       : ${CALC}"
    echo "IBRION     : ${IBRION}  -- ${IBRION_REASON}"
    echo "ICHARG     : ${ICHARG}"
    [[ -n "$CHGCAR_SRC" ]] && echo "chgcar     : $(readlink -f "$CHGCAR_SRC")"
    echo "tetragonal : forced on the seed (default; --no-tetragonal disables)"
    printf '%s\n' "$TETRA_REPORT" | sed 's/^/  /'
    echo "  recheck  : structure/editor/tetragonalize.py CONTCAR --check --reference POSCAR"
    echo "potcar     : $(readlink -f "$POTCAR_SRC")"
    echo "  md5      : $(md5sum "$POTCAR_SRC" | cut -d' ' -f1)"
    echo "vasp       : ${VASP_BIN}"
    echo "job name   : ${NAME}   walltime ${TIME}"
} > "$DEST/PROVENANCE.txt"

echo
echo "Wrote ${DEST}"
ls -1 "$DEST" | sed 's/^/  /'

if (( SUBMIT )); then
    ( cd "$DEST" && sbatch jobscript )
else
    echo
    echo "Submit with:  cd ${DEST} && sbatch jobscript"
fi
