#!/usr/bin/env bash
# lib/slurm_defaults.sh
# Shared SLURM / VASP defaults + jobscript-header generator for the ~/scripts
# toolkit. Every job-generating script sources this file so the cluster defaults
# live in ONE place — change them here and they update everywhere.
#
# Usage (from another script):
#   SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
#   source "${SCRIPT_DIR}/../lib/slurm_defaults.sh"
#
# Override any default for a single run by exporting it first, e.g.
#   VASP_QUEUE=development VASP_CORES=64 bash write_jobscript.sh
#
# ---------------------------------------------------------------------------
# Cluster defaults (TACC Lonestar6). ':=' means "set only if not already set",
# so an exported environment variable or a flag-set value always wins.
# ---------------------------------------------------------------------------
: "${VASP_ACCOUNT:=PHY24018}"
: "${VASP_QUEUE:=normal}"
: "${VASP_NODES:=1}"
: "${VASP_CORES:=128}"                       # one full LS6 node = 128 cores
: "${VASP_TIME:=48:00:00}"
: "${VASP_COMPILER_MODULES:=intel/19.1.1 impi/19.0.9}"   # only used with VASP_MODULE
# VASP_BIN is what ibrun launches (no -np on TACC). It defaults to Jeremy's own
# 6.5.1 build, which is what the tCuO relax / forced_tetra runs used; VASP_MODULE
# is empty to match, since a path needs no module. To go back to a module build:
#   VASP_MODULE=vasp/6.3.0 VASP_BIN=vasp_std bash write_jobscript.sh
: "${VASP_BIN:=/home1/10117/jerging27/software/vasp/vasp.6.5.1/bin/vasp_std}"
: "${VASP_MODULE:=}"                          # empty: no VASP module, use VASP_BIN

# ---------------------------------------------------------------------------
# vasp_slurm_header NAME NODES CORES QUEUE TIME ACCOUNT
# Prints a complete jobscript header: shebang, #SBATCH directives, module loads
# and OMP setting. Redirect it into your jobscript, e.g.
#   vasp_slurm_header "$NAME" "$NODES" "$CORES" "$QUEUE" "$TIME" "$ACCOUNT" > jobscript
# ---------------------------------------------------------------------------
vasp_slurm_header() {
    local name="$1" nodes="$2" cores="$3" queue="$4" time="$5" account="$6"
    local jobscript_name="${7:-jobscript}"
    local modules=""
    [[ -n "${VASP_MODULE}" ]] && modules="module load ${VASP_COMPILER_MODULES}
module load ${VASP_MODULE}"

    cat <<HDR
#!/bin/bash
# job name shown in the queue
#SBATCH -J ${name}
# standard output file (%j = job id)
#SBATCH -o ${name}_%j.out
# standard error file
#SBATCH -e ${name}_%j.err
# number of nodes
#SBATCH -N ${nodes}
# number of MPI tasks (one LS6 node = 128 cores)
#SBATCH -n ${cores}
# queue (partition)
#SBATCH -p ${queue}
# wall-time limit
#SBATCH -t ${time}
# allocation the hours are charged to
#SBATCH -A ${account}

# load TACC's default module set
module reset
${modules}
# one OpenMP thread per MPI task
export OMP_NUM_THREADS=1

# VASP binary used by this job
VASP=${VASP_BIN}
HDR
}

# ---------------------------------------------------------------------------
# die MESSAGE [EXIT_CODE]   — print an error to stderr and exit (default code 1)
# need_file PATH [LABEL]    — die unless PATH exists as a regular file
# need_cmd  NAME            — die unless NAME is on PATH
# confirm   PROMPT          — return 0 only if the user answers y/Y
# These give every script consistent, readable error handling.
# ---------------------------------------------------------------------------
die() { echo "ERROR: $1" >&2; exit "${2:-1}"; }

need_file() {
    [[ -f "$1" ]] || die "${2:-Required file} not found: $1"
}

need_cmd() {
    command -v "$1" >/dev/null 2>&1 || die "Required command not found on PATH: $1"
}

confirm() {
    local reply
    read -rp "$1 [y/N]: " reply
    [[ "$reply" =~ ^[Yy]$ ]]
}
