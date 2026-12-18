#!/usr/bin/env bash
# setup_phonopy.sh — build phonopy displacement runs for one structure.
#
# Takes a leaf of the phonons_with_phonopy tree (which holds POSCAR), generates
# the displacements, and writes one VASP deck per displacement plus a chained
# jobscript. Functional / magnetic order / branch are read from the path.
#
# The force calculations differ from an ordinary static run in three ways, all
# required for finite-difference phonons:
#   ISYM   = 0        VASP must not symmetrize forces on the DISPLACED cell;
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
ENCUT=700; KSPACING=""; STRUCTURE=""; LABEL_DIR=""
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
        --encut)     ENCUT="$2";     shift 2 ;;   # plane-wave cutoff, eV (default 700)
        --kspacing)  KSPACING="$2";  shift 2 ;;   # KSPACING in INCAR, no KPOINTS file
        --structure) STRUCTURE="$2"; shift 2 ;;   # copy this CONTCAR to LEAF/POSCAR, record it
        --label)     LABEL_DIR="$2"; shift 2 ;;   # workdir name (default phonopy_<dim>)
        --time)      TIME="$2";    shift 2 ;;
        --submit)    SUBMIT=1;     shift   ;;
        -y|--yes)    YES=1;        shift   ;;
        -h|--help)   usage ;;
        *) die "unknown option: $1" ;;
    esac
done
[[ -n "$LEAF" ]] || die "--leaf is required"
[[ -n "$STRUCTURE" ]] && mkdir -p "$LEAF"   # a new leaf must exist before readlink -f
LEAF="$(readlink -f "$LEAF")"
if [[ -n "$STRUCTURE" ]]; then          # seed the leaf from a finished relaxation
    STRUCTURE="$(readlink -f "$STRUCTURE")"
    cp "$STRUCTURE" "$LEAF/POSCAR"
    { echo "source   : ${STRUCTURE#$WORK/}"; echo "file     : CONTCAR -> POSCAR"
      echo "md5      : $(md5sum < "$STRUCTURE" | cut -d' ' -f1)"; echo "copied   : $(date -Iseconds)"
    } > "$LEAF/PROVENANCE.txt"
fi
need_file "$LEAF/POSCAR" "structure"

BRANCH="$(basename "$LEAF")"; ORDER="$(basename "$(dirname "$LEAF")")"
FUNC="$(basename "$(dirname "$(dirname "$LEAF")")")"
case "$FUNC" in pbe) GGA=PE ;; pbesol) GGA=PS ;; *) die "cannot read functional from path: $FUNC" ;; esac
SIGMA="$(variant_sigma "$VARIANT")"; EDIFF="$(variant_ediff "$VARIANT")"
MAGNETIC=1; [[ "$ORDER" == nomag_noU ]] && MAGNETIC=0
case "$BRANCH" in cubic) LABEL=CuO; SHORT=cubic ;; *) LABEL=t-CuO; SHORT=${BRANCH:8:4} ;; esac
# Empty unless --kspacing, so the default INCAR keeps its tags line for line.
KSPACING_LINES=""
[[ -n "$KSPACING" ]] && KSPACING_LINES=$'\n'"KSPACING    = ${KSPACING}         # k-mesh: largest allowed spacing between k-points, 1/A (2*pi included); VASP builds the mesh"$'\n'"KGAMMA      = .TRUE.       # that mesh includes the Gamma point"

TEMPLATES="${SCRIPT_DIR}/../../lib/run_templates"
# A 3x3 DIM matrix would give an unreadable name, and a second smearing in the
# same leaf would overwrite the first, so the name can be given.
WORKDIR="$LEAF/${LABEL_DIR:-phonopy_$(tr -d ' ' <<<"$DIM")}"
echo "leaf       : $LEAF"
echo "functional : $FUNC (GGA=$GGA)   order: $ORDER   branch: $BRANCH"
echo "supercell  : DIM = $DIM      displacement: $AMP Ang"
echo "encut      : $ENCUT   k-points: $( [[ -n "$KSPACING" ]] && echo "KSPACING $KSPACING" || echo "template 4x4x4" )"
echo "workdir    : $WORKDIR"

[[ -d "$WORKDIR" ]] && ! (( YES )) && { confirm "workdir exists, overwrite?" || die aborted; }
rm -rf "$WORKDIR"; mkdir -p "$WORKDIR"; cd "$WORKDIR"
cp "$LEAF/POSCAR" POSCAR

# ---- displacements -----------------------------------------------------------
{
    echo "# supercell = DIM times the POSCAR cell along each lattice vector"
    echo "DIM = $DIM"
    echo "# write the displaced supercells (POSCAR-001, ...)"
    echo "CREATE_DISPLACEMENTS = .TRUE."
    echo "# size of each atomic displacement, Angstrom"
    echo "DISPLACEMENT_DISTANCE = $AMP"
    if (( MAGNETIC )); then
        echo "# moment per atom: sets the magnetic symmetry phonopy uses"
        echo "MAGMOM = $(<"$TEMPLATES/magmom_${ORDER}.txt")"
    fi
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
    [[ -z "$KSPACING" ]] && cp "$TEMPLATES/KPOINTS" "$d/KPOINTS"   # KPOINTS would override KSPACING
    cp "$LEAF/../../../../relax/runs/AFII_PBE_Cu_pv/POTCAR" "$d/POTCAR" 2>/dev/null \
        || cp "${MAKE_RUN_POTCAR:-${WORK}/tCuO/relax/runs/AFII_PBE_Cu_pv/POTCAR}" "$d/POTCAR"
    {
        cat <<INC
SYSTEM      = $LABEL $FUNC $ORDER $BRANCH: phonopy force run $d (DIM $DIM)   # run label only; no effect on the calculation
ISTART      = 0            # start from new wavefunctions (do not read a WAVECAR)
ICHARG      = 2            # start from summed free-atom densities
PREC        = Accurate     # fine FFT grids, avoids aliasing errors in forces
ENCUT       = $ENCUT          # plane-wave cutoff, eV${KSPACING_LINES}
EDIFF       = $EDIFF         # SCF converged when the energy changes by less than this, eV
NELM        = 200          # most electronic (SCF) steps allowed
ISMEAR      = 0            # Gaussian smearing of occupations near the Fermi level
SIGMA       = $SIGMA         # smearing width, eV
LASPH       = .TRUE.       # include non-spherical gradient-correction terms inside the PAW spheres (matters for 3d)
GGA         = $GGA           # exchange-correlation functional: PE = PBE, PS = PBEsol
GGA_COMPAT  = .FALSE.      # keeps the full lattice symmetry in the gradient correction (VASP default is .TRUE.)
VOSKOWN     = 1            # Vosko-Wilk-Nusair interpolation of spin-polarized correlation; NOT SURE it does anything for PBE/PBEsol; carried over from the production INCAR
NCORE       = 16           # cores sharing one band (speed only)

IBRION      = -1           # no ionic updates (forces at fixed positions)
NSW         = 0            # zero ionic steps
LWAVE       = .FALSE.      # do not write WAVECAR
LCHARG      = .FALSE.      # do not write CHGCAR

# Finite-difference force run. ISYM=0: VASP must not symmetrize forces on the
# displaced cell -- phonopy applies the symmetry of the undisplaced one.
ISYM        = 0            # no symmetry: forces from the displaced cell are not symmetrized
LREAL       = .FALSE.      # projectors in reciprocal space; avoids real-space force noise
ADDGRID     = .TRUE.       # extra-fine grid for the augmentation charges; cleaner forces
INC
        if (( MAGNETIC )); then
            cat <<INC

ISPIN       = 2            # spin-polarized
LMAXMIX     = 4            # pass d (l = 2) parts of the density through the mixer; needed with +U
MAGMOM = $(<"$TEMPLATES/magmom_${ORDER}.txt")   # starting moment per ion, uB (sign sets the ordering)

AMIX        = 0.2          # charge-density mixing fraction
BMIX        = 0.0001       # Kerker cutoff for charge mixing (this small = almost no Kerker damping)
AMIX_MAG    = 0.6          # magnetization-density mixing fraction
BMIX_MAG    = 0.001        # Kerker cutoff for magnetization mixing

LDAU        = .TRUE.       # switch on DFT+U
LDAUTYPE    = 2            # Dudarev form: only U - J enters
LDAUL       = 2 -1         # per species: U on Cu d (l = 2); none on O (-1)
LDAUU       = 7.00 0       # U per species, eV: Cu 7, O 0
LDAUJ       = 0 0          # J per species, eV
LDAUPRINT   = 1            # write the +U occupation matrices to OUTCAR
INC
        else
            printf '\nISPIN       = 1            # not spin-polarized (non-magnetic)\n'
        fi
    } > "$d/INCAR"
done

# ---- chained jobscript -------------------------------------------------------
bash "${SCRIPT_DIR}/../../jobs/write_chain_vasp_jobscript.sh" \
    --dirs "${DIRS[*]}" --name "ph_${FUNC}_${ORDER}_${SHORT}${LABEL_DIR:+_${LABEL_DIR#phonopy_}}" \
    --time "$TIME" --out jobscript -y > /dev/null
echo "wrote $WORKDIR/jobscript  (${#DIRS[@]} force runs)"

# ---- post-processing conf files, with MAGMOM already in them ----------------
# phonopy rebuilds force constants on every call, so the magnetic symmetry must
# be supplied every time. --magmom on the command line is SILENTLY IGNORED; if
# it is missing here you get the non-magnetic symmetry and wrong force
# constants, with no error.
for cf in band mesh; do
    {
        echo "# supercell used for the force runs"
        echo "DIM = $DIM"
        echo "# read displacements and forces from FORCE_SETS"
        echo "FORCE_SETS = READ"
        if (( MAGNETIC )); then
            echo "# moment per atom: sets the magnetic symmetry phonopy uses"
            echo "MAGMOM = $(<"$TEMPLATES/magmom_${ORDER}.txt")"
        fi
        # The default symfc-projector FC symmetrization ignores MAGMOM and
        # averages the force constants back to the non-magnetic space group
        # (phonopy 4.5.0 and 4.7.2). "traditional" only enforces translation
        # + permutation. Lowercase matters: 4.5.0 compares it literally.
        # NOTE 4.5.0 ignores this key in a conf file -- the --fc-calc flag in
        # NEXT.txt is what actually takes effect there.
        echo "# force-constant symmetrization: translation + permutation only (keeps magnetic FCs)"
        echo "FC_CALCULATOR = traditional"
        if [[ $cf == band ]]; then
            # Explicit simple-tetragonal path in the 64-atom conventional cell.
            # NOT "BAND = AUTO": phonopy refuses auto with MAGMOM, and for the
            # non-magnetic runs seekpath silently reduces to the primitive cell
            # and picks its own path, so the bands stop being comparable
            # between structures.
            if [[ $BRANCH == cubic ]]; then
                # fcc primitive cell, Derzsi 2014 Fig. 3 path W-L-G-X-W-K
                echo "# q-path, fractions of the primitive fcc reciprocal vectors"
                echo "BAND = 1/4 1/2 3/4  1/2 1/2 1/2  0 0 0  0 1/2 1/2  1/4 1/2 3/4  3/8 3/8 3/4"
                echo "# labels of the path points"
                echo "BAND_LABELS = W L \\Gamma X W K"
            else
                echo "# q-path, fractions of the tetragonal reciprocal vectors"
                echo "BAND = 0 0 0  0 1/2 0  1/2 1/2 0  0 0 0  0 0 1/2  0 1/2 1/2  1/2 1/2 1/2  0 0 1/2"
                echo "# labels of the path points"
                echo "BAND_LABELS = \\Gamma X M \\Gamma Z R A Z"
            fi
            echo "# q-points per path segment"
            echo "BAND_POINTS = 101"
        else
            echo "# q-mesh for the density of states"
            echo "MP = 8 8 8"
            echo "# compute the phonon DOS"
            echo "DOS = .TRUE."
        fi
    } > "${cf}.conf"
done
echo "wrote band.conf and mesh.conf$( (( MAGNETIC )) && echo ' (MAGMOM included)')"

cat > NEXT.txt <<TXT
After the forces are done, from this directory:

    export RAYON_NUM_THREADS=1 OMP_NUM_THREADS=1       # one thread; OpenBLAS fails on a login node otherwise
    source ~/.venvs/crystal/bin/activate               # phonopy 4.5.0, the post-processing version
    phonopy-init -f disp-*/vasprun.xml                 # writes FORCE_SETS (phonopy 4: -f moved to phonopy-init)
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
