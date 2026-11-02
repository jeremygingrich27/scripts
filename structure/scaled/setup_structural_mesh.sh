#!/usr/bin/env bash
# setup_structural_mesh.sh
# Build a 2D (a=b in-plane) x (c) structural mesh around an already-relaxed /
# forced structure, plus the SLURM jobscript(s) that run the whole mesh.
#
# The mesh is centred on the unscaled structure: you give a percentage span per
# axis and a step in percent, and the scales run 1 +/- span in those steps, so
# scale 1.0 (the input structure) is always a mesh point. Run it with no --a/--c
# and it asks for the percentages.
#
# Run it from a directory holding a complete VASP input set (POSCAR, INCAR,
# KPOINTS, POTCAR) and, normally, the OUTCAR of the unscaled run — e.g.
#   .../elongated/forced_tetra
# It creates
#   structural_mesh/POSCAR_a_<sa>_c_<sc>/{POSCAR,INCAR,KPOINTS,POTCAR[,CHGCAR]}
#   structural_mesh/mesh_index.dat      — dir, scales, resulting a/b/c, volume
#   structural_mesh/jobscript[_partN]   — sequential, independent VASP runs
#
# Each mesh POSCAR is the source POSCAR with its lattice vectors scaled by
# (sa, sa, sc) via structure/editor/poscar_scaler.py; fractional coordinates and
# the line-2 scale factors are left untouched, so a forced-tetrahedral internal
# geometry is carried through unchanged and any per-axis line-2 factors compose.
#
# Walltime comes from the unscaled OUTCAR ("Elapsed time (sec):") x --safety.
# The mesh job requests that x (number of structures); if that exceeds --max-time
# (the queue limit) the mesh is split across jobscript_part1, _part2, ... Every
# jobscript is delegated to jobs/write_chain_vasp_jobscript.sh with no files
# copied forward, so the runs are sequential but independent, and directories
# that already hold a COMPLETED file are skipped on a resubmit.
set -euo pipefail

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"      # resolve the ~ symlink
SCRIPT_DIR="$(dirname "$SCRIPT_PATH")"
source "${SCRIPT_DIR}/../../lib/slurm_defaults.sh"
source "${SCRIPT_DIR}/../../lib/mesh_lib.sh"
PSCALER="${SCRIPT_DIR}/../editor/poscar_scaler.py"
WCHAIN="${SCRIPT_DIR}/../../jobs/write_chain_vasp_jobscript.sh"

# ---- defaults (all overridable) --------------------------------------------
A_PCT="4"                      # in-plane (a=b) span, percent either side of 1.0
C_PCT="4"                      # c-axis span, percent either side of 1.0
STEP_PCT="1"                   # step in percent (both axes unless overridden)
A_STEP=""; C_STEP=""           # per-axis step overrides
A_SPEC=""; C_SPEC=""           # advanced: explicit list/range instead of a span
A_GIVEN=0; C_GIVEN=0; STEP_GIVEN=0
OUT="./structural_mesh"
SRC_POSCAR="POSCAR"
SRC_OUTCAR="OUTCAR"
DECIMALS=""                    # scale rounding in dir names (default: what the step needs)
COPY_CHGCAR=0
EXTRA_FILES=""                 # further files to copy into every mesh dir
SAFETY="1.2"                   # per-structure walltime = OUTCAR elapsed x this
TIME_OVERRIDE=""               # skip the OUTCAR, use this per-structure time
MAX_TIME="48:00:00"            # queue walltime limit -> chunking threshold
MAKE_JOBS=1
ASSUME_YES=0
JOBNAME=""                     # default: <basename of PWD>_mesh
NODES="${VASP_NODES}"; CORES="${VASP_CORES}"; QUEUE="${VASP_QUEUE}"
ACCOUNT="${VASP_ACCOUNT}"

usage() {
    cat <<USAGE
Usage: $(basename "$0") [options]

Run from a directory with POSCAR, INCAR, KPOINTS, POTCAR (+ the unscaled OUTCAR).
Builds ${OUT}/POSCAR_a_<sa>_c_<sc>/ input decks and the mesh jobscript(s).

Mesh options (percentages, centred on the unscaled structure):
      --a PCT         in-plane a=b span, +/- percent      (default: ${A_PCT})
      --c PCT         c-axis span, +/- percent            (default: ${C_PCT})
      --step PCT      step in percent, both axes          (default: ${STEP_PCT})
      --a-step PCT    in-plane step, overrides --step
      --c-step PCT    c-axis step, overrides --step
                      --a/--c also accept an explicit "0.98 1.0 1.02" list or a
                      lo:hi:step range if you need an off-centre mesh.
      --out DIR       output root                         (default: ${OUT})
      --poscar FILE   structure to scale (e.g. CONTCAR)   (default: ${SRC_POSCAR})
      --decimals N    scale-factor rounding in dir names  (default: step-dependent)
      --chgcar        also copy CHGCAR into every mesh directory
      --extra "F1 F2" additional files to copy into every mesh directory

Walltime options:
      --outcar FILE   OUTCAR to time the unscaled run from (default: ${SRC_OUTCAR})
      --time-per-calc T   use T (HH:MM:SS or seconds) instead of the OUTCAR
      --safety F      multiply the per-structure time by F  (default: ${SAFETY})
      --max-time T    queue walltime limit; the mesh is split into
                      jobscript_partN chunks that each fit (default: ${MAX_TIME})

Job options:
      --name NAME     SLURM job name stem       (default: <dirname>_mesh)
  -N, --nodes N       nodes                     (default: ${NODES})
  -n, --cores N       cores                     (default: ${CORES})
  -q, --queue NAME    partition                 (default: ${QUEUE})
  -A, --account NAME  allocation                (default: ${ACCOUNT})
      --no-jobscripts build the decks only
  -y, --yes           don't prompt if OUT already exists
  -h, --help          show this help and exit
USAGE
}

# --a/--c take a percentage; a value holding ':' or a space is an explicit
# scale list/range instead, kept for off-centre meshes.
set_axis() {
    local axis="$1" val="$2"
    if [[ "$val" == *:* || "$val" == *[[:space:]]* ]]; then
        [[ "$axis" == a ]] && A_SPEC="$val" || C_SPEC="$val"
    else
        [[ "$axis" == a ]] && A_PCT="$val"  || C_PCT="$val"
    fi
    [[ "$axis" == a ]] && A_GIVEN=1 || C_GIVEN=1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --a)          set_axis a "${2:?--a needs a value}";       shift 2 ;;
        --c)          set_axis c "${2:?--c needs a value}";       shift 2 ;;
        --step)       STEP_PCT="${2:?--step needs a value}"; STEP_GIVEN=1; shift 2 ;;
        --a-step)     A_STEP="${2:?--a-step needs a value}";     shift 2 ;;
        --c-step)     C_STEP="${2:?--c-step needs a value}";     shift 2 ;;
        --out)        OUT="${2:?--out needs a value}";           shift 2 ;;
        --poscar)     SRC_POSCAR="${2:?--poscar needs a value}"; shift 2 ;;
        --decimals)   DECIMALS="${2:?--decimals needs a value}"; shift 2 ;;
        --chgcar)     COPY_CHGCAR=1; shift ;;
        --extra)      EXTRA_FILES="${2:?--extra needs a value}"; shift 2 ;;
        --outcar)     SRC_OUTCAR="${2:?--outcar needs a value}"; shift 2 ;;
        --time-per-calc) TIME_OVERRIDE="${2:?--time-per-calc needs a value}"; shift 2 ;;
        --safety)     SAFETY="${2:?--safety needs a value}";     shift 2 ;;
        --max-time)   MAX_TIME="${2:?--max-time needs a value}"; shift 2 ;;
        --name)       JOBNAME="${2:?--name needs a value}";      shift 2 ;;
        -N|--nodes)   NODES="${2:?--nodes needs a value}";       shift 2 ;;
        -n|--cores)   CORES="${2:?--cores needs a value}";       shift 2 ;;
        -q|--queue)   QUEUE="${2:?--queue needs a value}";       shift 2 ;;
        -A|--account) ACCOUNT="${2:?--account needs a value}";   shift 2 ;;
        --no-jobscripts) MAKE_JOBS=0; shift ;;
        -y|--yes)     ASSUME_YES=1; shift ;;
        -h|--help)    usage; exit 0 ;;
        *) echo "ERROR: unknown option '$1'" >&2; usage >&2; exit 1 ;;
    esac
done

# ---- validate inputs --------------------------------------------------------
need_cmd python3
need_file "$SRC_POSCAR" "source structure"
for f in INCAR KPOINTS POTCAR; do need_file "$f" "input file $f"; done
need_file "$PSCALER" "poscar_scaler.py"
if (( MAKE_JOBS )); then need_file "$WCHAIN" "write_chain_vasp_jobscript.sh"; fi
if (( COPY_CHGCAR )); then need_file CHGCAR "CHGCAR (--chgcar was given)"; fi
for f in $EXTRA_FILES; do need_file "$f" "extra file $f"; done

[[ -z "$JOBNAME" ]] && JOBNAME="$(basename "$PWD")_mesh"

# ---- per-structure walltime -------------------------------------------------
if [[ -n "$TIME_OVERRIDE" ]]; then
    BASE_SECS=$(hms_to_secs "$TIME_OVERRIDE")
    TIME_SRC="--time-per-calc ${TIME_OVERRIDE}"
else
    need_file "$SRC_OUTCAR" "unscaled OUTCAR (or pass --time-per-calc)"
    BASE_SECS=$(outcar_elapsed "$SRC_OUTCAR") \
        || die "no 'Elapsed time (sec):' in ${SRC_OUTCAR} — the run never finished; pass --time-per-calc"
    TIME_SRC="${SRC_OUTCAR}"
fi
PER_SECS=$(awk -v b="$BASE_SECS" -v f="$SAFETY" 'BEGIN{printf "%d", b*f + 0.999999}')
(( PER_SECS > 0 )) || die "per-structure walltime resolved to 0 s"
MAX_SECS=$(hms_to_secs "$MAX_TIME")
(( MAX_SECS >= PER_SECS )) \
    || die "one structure needs $(secs_to_hms "$PER_SECS") but --max-time is ${MAX_TIME}"

# ---- ask for the spans if they weren't given --------------------------------
if [[ -t 0 ]] && (( ! ASSUME_YES )) && (( ! A_GIVEN || ! C_GIVEN || ! STEP_GIVEN )); then
    echo "Mesh is centred on the unscaled structure (scale 1.0); spans are +/- percent."
    if (( ! A_GIVEN )); then
        read -rp "  in-plane a=b span [%] [${A_PCT}]: " reply
        if [[ -n "$reply" ]]; then set_axis a "$reply"; fi
    fi
    if (( ! C_GIVEN )); then
        read -rp "  c-axis span      [%] [${C_PCT}]: " reply
        if [[ -n "$reply" ]]; then set_axis c "$reply"; fi
    fi
    if (( ! STEP_GIVEN )); then
        read -rp "  step             [%] [${STEP_PCT}]: " reply
        if [[ -n "$reply" ]]; then STEP_PCT="$reply"; fi
    fi
    echo
fi

# ---- resolve the mesh -------------------------------------------------------
: "${A_STEP:=$STEP_PCT}"
: "${C_STEP:=$STEP_PCT}"
is_number() { [[ "$1" =~ ^[0-9]+(\.[0-9]+)?$ ]]; }
for v in "$A_PCT" "$C_PCT" "$A_STEP" "$C_STEP"; do
    is_number "$v" || die "spans and steps must be non-negative numbers (got '$v')"
done

if [[ -n "$A_SPEC" ]]; then
    mapfile -t AS < <(gen_values "$A_SPEC" "${DECIMALS:-2}")
    A_DESC="spec ${A_SPEC}"
else
    mapfile -t AS < <(pct_scales "$A_PCT" "$A_STEP" "$DECIMALS")
    A_DESC="+/-${A_PCT}% step ${A_STEP}%"
fi
if [[ -n "$C_SPEC" ]]; then
    mapfile -t CS < <(gen_values "$C_SPEC" "${DECIMALS:-2}")
    C_DESC="spec ${C_SPEC}"
else
    mapfile -t CS < <(pct_scales "$C_PCT" "$C_STEP" "$DECIMALS")
    C_DESC="+/-${C_PCT}% step ${C_STEP}%"
fi
(( ${#AS[@]} && ${#CS[@]} )) || die "empty a or c scale list"
NSTRUCT=$(( ${#AS[@]} * ${#CS[@]} ))

PER_CHUNK=$(( MAX_SECS / PER_SECS ))
(( PER_CHUNK < 1 )) && PER_CHUNK=1
NCHUNK=$(( (NSTRUCT + PER_CHUNK - 1) / PER_CHUNK ))

echo "Source structure : ${SRC_POSCAR}"
echo "a=b scales (${#AS[@]}, ${A_DESC}) : ${AS[*]}"
echo "c    scales (${#CS[@]}, ${C_DESC}) : ${CS[*]}"
echo "Mesh points      : ${NSTRUCT}"
echo "Unscaled run     : $(secs_to_hms "$BASE_SECS") (from ${TIME_SRC})"
echo "Per structure    : $(secs_to_hms "$PER_SECS")  (x${SAFETY} safety)"
echo "Mesh total       : $(secs_to_hms $(( PER_SECS * NSTRUCT )))"
if (( MAKE_JOBS )); then
    if (( NCHUNK > 1 )); then
        echo "Jobscripts       : ${NCHUNK} x jobscript_partN (<= ${PER_CHUNK} structures, ${MAX_TIME} each)"
    else
        echo "Jobscripts       : 1 x jobscript"
    fi
fi
echo "Output root      : ${OUT}"
echo

if [[ -d "$OUT" ]] && (( ! ASSUME_YES )); then
    confirm "OUT '$OUT' exists — write into it?" || die "aborted"
fi

# ---- build the decks --------------------------------------------------------
COMMENT="$(head -1 "$SRC_POSCAR")"
mkdir -p "$OUT"
DIRS=()
for sa in "${AS[@]}"; do
    for sc in "${CS[@]}"; do
        d="POSCAR_a_${sa}_c_${sc}"
        DIRS+=("$d")
        mkdir -p "${OUT}/${d}"
        python3 "$PSCALER" single "$SRC_POSCAR" "$sa" "$sa" "$sc" \
                -o "${OUT}/${d}/POSCAR" >/dev/null
        sed -i "1s|.*|${COMMENT}  [mesh a=${sa} c=${sc}]|" "${OUT}/${d}/POSCAR"
        cp INCAR KPOINTS POTCAR "${OUT}/${d}/"
        if (( COPY_CHGCAR )); then cp CHGCAR "${OUT}/${d}/"; fi
        for f in $EXTRA_FILES; do cp "$f" "${OUT}/${d}/"; done
    done
done
echo "Built ${#DIRS[@]} mesh directories under ${OUT}/"

# ---- mesh_index.dat: dir, scales, resulting cell ----------------------------
{
    printf "# %-28s %8s %8s %12s %12s %12s %14s\n" \
           dir a_scale c_scale a_Ang b_Ang c_Ang volume_Ang3
    for d in "${DIRS[@]}"; do
        read -r sa sc <<< "$(sed -E 's/POSCAR_a_([^_]+)_c_(.+)/\1 \2/' <<< "$d")"
        read -r a b c v <<< "$(python3 - "${OUT}/${d}/POSCAR" "${SCRIPT_DIR}/../editor" <<'PY'
import sys
sys.path.insert(0, sys.argv[2])
import poscar_lib as pl
L = pl.lattice_lengths(sys.argv[1])
print(f"{L[0]:.6f} {L[1]:.6f} {L[2]:.6f} {pl.cell_volume(sys.argv[1]):.6f}")
PY
)"
        printf "  %-28s %8s %8s %12s %12s %12s %14s\n" "$d" "$sa" "$sc" "$a" "$b" "$c" "$v"
    done
} > "${OUT}/mesh_index.dat"
echo "Wrote ${OUT}/mesh_index.dat"

# ---- jobscripts -------------------------------------------------------------
if (( MAKE_JOBS )); then
    (
        cd "$OUT"
        i=0; part=0
        while (( i < NSTRUCT )); do
            part=$(( part + 1 ))
            chunk=("${DIRS[@]:i:PER_CHUNK}")
            i=$(( i + PER_CHUNK ))
            if (( NCHUNK > 1 )); then
                out="jobscript_part${part}"; name="${JOBNAME}_p${part}"
            else
                out="jobscript";             name="${JOBNAME}"
            fi
            t=$(secs_to_hms $(( PER_SECS * ${#chunk[@]} )))
            # no --copy: the runs are sequential but fully independent
            bash "$WCHAIN" -y --dirs "${chunk[*]}" --out "$out" --name "$name" \
                 -N "$NODES" -n "$CORES" -q "$QUEUE" -t "$t" -A "$ACCOUNT" >/dev/null
            echo "Wrote ${OUT}/${out}: ${#chunk[@]} structures, -t ${t}"
        done
    )
fi

echo
echo "Next: rsync ${OUT} to \$WORK on TACC, then from inside it:"
if (( MAKE_JOBS && NCHUNK > 1 )); then
    echo "  for j in jobscript_part*; do sbatch \$j; done"
elif (( MAKE_JOBS )); then
    echo "  sbatch jobscript"
fi
echo "  (each directory is skipped on resubmit once it holds a COMPLETED file)"
echo "  parse results with: bash ~/scripts/util/parse_data.sh -x"
