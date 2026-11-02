#!/usr/bin/env bash
# setup_phonopy.sh — build phonopy displacement runs for one structure.
#
# Takes a leaf of the phonons_with_phonopy tree (which holds POSCAR), generates
# the displacements, and writes one VASP deck per displacement plus a chained
# jobscript. Functional / magnetic order / branch are read from the path.
#
# The force calculations differ from an ordinary static run in three ways, all
# required for finite-difference phonons:
#   ISYM   = 0        VASP must not symmetrise forces on the DISPLACED cell;
#                     phonopy applies the symmetry of the UNDISPLACED one
#   LREAL  = .FALSE.  real-space projection adds force noise
#   ADDGRID= .TRUE.   denser aug grid, for cleaner forces
#
# MAGMOM must go in the phonopy conf file, never on the command line -- phonopy
# silently ignores --magmom and you get the non-magnetic symmetry (2
# displacements for AFII instead of 4).
#
# Usage: setup_phonopy.sh --leaf DIR [--dim "1 1 1"] [--amplitude 0.01] [--submit]

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
source "${SCRIPT_DIR}/../../lib/slurm_defaults.sh"
source "${SCRIPT_DIR}/../../lib/vasp_variants.sh"

LEAF=""; DIM="1 1 1"; AMP=0.01; VARIANT="sigma005_e8"; SUBMIT=0; YES=0
# 8 h, not the 48 h default: this is N static SCF runs, not a relaxation.
# A 64-atom magnetic static run is ~25 min at ISYM=2, ~40 min at the ISYM=0
# these force runs need, so 4 displacements is ~3 h. Short jobs backfill sooner.
TIME="08:00:00"

usage() { sed -n '2,20p' "$0"; exit 0; }
while [[ $# -gt 0 ]]; do
    case "$1" in
        --leaf)      LEAF="$2";    shift 2 ;;
        --dim)       DIM="$2";     shift 2 ;;
        --amplitude) AMP="$2";     shift 2 ;;
        --variant)   VARIANT="$2"; shift 2 ;;
        --time)      TIME="$2";    shift 2 ;;
        --submit)    SUBMIT=1;     shift   ;;
        -y|--yes)    YES=1;        shift   ;;
        -h|--help)   usage ;;
        *) die "unknown option: $1" ;;
    esac
done
[[ -n "$LEAF" ]] || die "--leaf is required"
LEAF="$(readlink -f "$LEAF")"
need_file "$LEAF/POSCAR" "structure"

BRANCH="$(basename "$LEAF")"; ORDER="$(basename "$(dirname "$LEAF")")"
FUNC="$(basename "$(dirname "$(dirname "$LEAF")")")"
case "$FUNC" in pbe) GGA=PE ;; pbesol) GGA=PS ;; *) die "cannot read functional from path: $FUNC" ;; esac
SIGMA="$(variant_sigma "$VARIANT")"; EDIFF="$(variant_ediff "$VARIANT")"
MAGNETIC=1; [[ "$ORDER" == nomag_noU ]] && MAGNETIC=0

TEMPLATES="${SCRIPT_DIR}/../../lib/run_templates"
WORKDIR="$LEAF/phonopy_$(tr -d ' ' <<<"$DIM")"
echo "leaf       : $LEAF"
echo "functional : $FUNC (GGA=$GGA)   order: $ORDER   branch: $BRANCH"
echo "supercell  : DIM = $DIM      displacement: $AMP Ang"
echo "workdir    : $WORKDIR"

[[ -d "$WORKDIR" ]] && ! (( YES )) && { confirm "workdir exists, overwrite?" || die aborted; }
rm -rf "$WORKDIR"; mkdir -p "$WORKDIR"; cd "$WORKDIR"
cp "$LEAF/POSCAR" POSCAR

# ---- displacements -----------------------------------------------------------
{
    echo "DIM = $DIM"
    echo "CREATE_DISPLACEMENTS = .TRUE."
    echo "DISPLACEMENT_DISTANCE = $AMP"
    (( MAGNETIC )) && echo "MAGMOM = $(<"$TEMPLATES/magmom_${ORDER}.txt")"
} > disp.conf
phonopy disp.conf > phonopy_disp.log 2>&1 || die "phonopy failed (see $WORKDIR/phonopy_disp.log)"
mapfile -t DISPS < <(ls POSCAR-[0-9]* 2>/dev/null | sort)
(( ${#DISPS[@]} )) || die "phonopy generated no displacements (see phonopy_disp.log)"
echo "displacements: ${#DISPS[@]}"
grep -iE "space group|magnetic" phonopy_disp.log | sed 's/^/    /' || true

# ---- one deck per displacement ----------------------------------------------
DIRS=()
for f in "${DISPS[@]}"; do
    d="disp-${f#POSCAR-}"; mkdir -p "$d"; DIRS+=("$d")
    cp "$f" "$d/POSCAR"
    cp "$TEMPLATES/KPOINTS" "$d/KPOINTS"
    cp "$LEAF/../../../../relax/runs/AFII_PBE_Cu_pv/POTCAR" "$d/POTCAR" 2>/dev/null \
        || cp "${MAKE_RUN_POTCAR:-${WORK}/tCuO/relax/runs/AFII_PBE_Cu_pv/POTCAR}" "$d/POTCAR"
    {
        cat <<INC
SYSTEM      = t-CuO $FUNC $ORDER $BRANCH: phonopy force run $d (DIM $DIM)
ISTART      = 0
ICHARG      = 2
PREC        = Accurate
ENCUT       = 700
EDIFF       = $EDIFF
NELM        = 200
ISMEAR      = 0
SIGMA       = $SIGMA
LASPH       = .TRUE.
GGA         = $GGA
GGA_COMPAT  = .FALSE.
VOSKOWN     = 1
NCORE       = 16

IBRION      = -1
NSW         = 0
LWAVE       = .FALSE.
LCHARG      = .FALSE.

# Finite-difference force run. ISYM=0: VASP must not symmetrise forces on the
# displaced cell -- phonopy applies the symmetry of the undisplaced one.
ISYM        = 0
LREAL       = .FALSE.
ADDGRID     = .TRUE.
INC
        if (( MAGNETIC )); then
            cat <<INC

ISPIN       = 2
LMAXMIX     = 4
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
            printf '\nISPIN       = 1\n'
        fi
    } > "$d/INCAR"
done

# ---- chained jobscript -------------------------------------------------------
bash "${SCRIPT_DIR}/../../jobs/write_chain_vasp_jobscript.sh" \
    --dirs "${DIRS[*]}" --name "ph_${FUNC}_${ORDER}_${BRANCH:8:4}" \
    --time "$TIME" --out jobscript -y > /dev/null
echo "wrote $WORKDIR/jobscript  (${#DIRS[@]} force runs)"

# ---- post-processing conf files, with MAGMOM already in them ----------------
# phonopy rebuilds force constants on every call, so the magnetic symmetry must
# be supplied every time. --magmom on the command line is SILENTLY IGNORED; if
# it is missing here you get the non-magnetic symmetry and wrong force
# constants, with no error.
for cf in band mesh; do
    {
        echo "DIM = $DIM"
        echo "FORCE_SETS = READ"
        (( MAGNETIC )) && echo "MAGMOM = $(<"$TEMPLATES/magmom_${ORDER}.txt")"
        # The default symfc-projector FC symmetrization ignores MAGMOM and
        # averages the force constants back to the non-magnetic space group
        # (phonopy 4.5.0 and 4.7.2). "traditional" only enforces translation
        # + permutation. Lowercase matters: 4.5.0 compares it literally.
        # NOTE 4.5.0 ignores this key in a conf file -- the --fc-calc flag in
        # NEXT.txt is what actually takes effect there.
        echo "FC_CALCULATOR = traditional"
        if [[ $cf == band ]]; then
            # Explicit simple-tetragonal path in the 64-atom conventional cell.
            # NOT "BAND = AUTO": phonopy refuses auto with MAGMOM, and for the
            # non-magnetic runs seekpath silently reduces to the primitive cell
            # and picks its own path, so the bands stop being comparable
            # between structures.
            echo "BAND = 0 0 0  0 1/2 0  1/2 1/2 0  0 0 0  0 0 1/2  0 1/2 1/2  1/2 1/2 1/2  0 0 1/2"
            echo "BAND_LABELS = \\Gamma X M \\Gamma Z R A Z"
            echo "BAND_POINTS = 101"
        else
            echo "MP = 8 8 8"
            echo "DOS = .TRUE."
        fi
    } > "${cf}.conf"
done
echo "wrote band.conf and mesh.conf (MAGMOM included)"

cat > NEXT.txt <<TXT
After the forces are done, from this directory:

    phonopy -f disp-*/vasprun.xml     # writes FORCE_SETS
    phonopy --config band.conf --fc-calc traditional    # band structure
    phonopy --config mesh.conf --fc-calc traditional    # DOS

band.conf and mesh.conf already carry MAGMOM. Do NOT drop it and do NOT pass
--magmom on the command line: phonopy ignores the flag silently, and without
the magnetic symmetry you get the wrong force constants with no error.
Check any phonopy run printed "Magnetic space group UNI number" -- if that
line is absent, magnetism was not used. That line is NOT enough on its own:
the log must also say "Max drift after traditional symmetrization". If it
says "...by symfc projector", the magnetic part of the force constants was
averaged away (see ~/Research/PITFALLS.md).
Also: if a FORCE_CONSTANTS file is in this directory, phonopy reads it
INSTEAD of FORCE_SETS without warning. Check the log says
'Displacement-force dataset was read from "FORCE_SETS"'.
TXT

(( SUBMIT )) && ( cd "$WORKDIR" && sbatch jobscript )
echo "submit with: cd $WORKDIR && sbatch jobscript"
