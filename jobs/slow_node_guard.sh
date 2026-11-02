#!/usr/bin/env bash
# slow_node_guard.sh — abort and resubmit a VASP job that lands on a
# pathologically slow node, instead of burning the full walltime.
#
# WHY: LS6 nodes intermittently run VASP 100-200x slower than normal with
# byte-identical inputs (1700-8700 s per SCF step against 17-50 s). See
# ~/scripts/jobs/known_bad_nodes.README. Left alone, such a job silently
# consumes its entire reservation and produces nothing.
#
# Backgrounded from a jobscript; it is emitted automatically by
# vasp_slurm_header (lib/slurm_defaults.sh), so generators need do nothing.
# It locates the run's own OUTCAR/OSZICAR under --root, which makes it
# independent of jobscript shape (single run, chain, repeat_relax, ...).
#
# Three stages:
#   A  wait for VASP to actually start        (--startup-timeout, default 1800 s)
#      -- covers any file staging the jobscript does before ibrun
#   B  first SCF step must appear within      (--first-loop-timeout, default 600 s)
#      and take less than                     (--max-step, default 150 s)
#   C  thereafter, OSZICAR must keep moving   (--stall-timeout, default 600 s)
#
# On abort: record the node in <root>/.guard_excluded, resubmit the jobscript
# excluding every node known bad, then cancel this job. Retries are capped.
#
# OSZICAR is used for progress, never OUTCAR: OUTCAR's write buffer can lag
# many minutes behind on Lustre and will read as "no progress" on a healthy run.

set -uo pipefail

ROOT="$PWD"
JOBSCRIPT="jobscript"
STARTUP_TIMEOUT=1800
FIRST_LOOP_TIMEOUT=600
MAX_STEP=150
STALL_TIMEOUT=600
MAX_RETRIES=3
POLL=15
BAD_LIST="$HOME/scripts/jobs/known_bad_nodes.txt"

# A bare first argument is an OUTCAR path, accepted for backward compatibility
# with jobscripts patched before the guard could find it itself. It is only
# used as a hint for which directory to watch.
[[ $# -gt 0 && "$1" != --* ]] && { ROOT="$(dirname "$1")"; shift; }

while [[ $# -gt 0 ]]; do
    case "$1" in
        --root)               ROOT="$2";               shift 2 ;;
        --jobscript)          JOBSCRIPT="$2";          shift 2 ;;
        --startup-timeout)    STARTUP_TIMEOUT="$2";    shift 2 ;;
        --first-loop-timeout) FIRST_LOOP_TIMEOUT="$2"; shift 2 ;;
        --max-step)           MAX_STEP="$2";           shift 2 ;;
        --stall-timeout)      STALL_TIMEOUT="$2";      shift 2 ;;
        --max-retries)        MAX_RETRIES="$2";        shift 2 ;;
        *) echo "slow_node_guard: unknown option $1" >&2; exit 2 ;;
    esac
done

START=$(date +%s)
NODE="${SLURMD_NODENAME:-$(hostname -s)}"
JOB="${SLURM_JOB_ID:-}"
LOG="$ROOT/.guard.log"

log() { echo "[guard $(date +%H:%M:%S)] $*" >> "$LOG"; }

# Newest mtime among the run's OSZICARs (root and one level down, so a chain
# job moving between decks is tracked with no special-casing). Echoes 0 if none.
newest() {
    local pat="$1" newest=0 m f
    for f in "$ROOT"/$pat "$ROOT"/*/$pat; do
        [[ -f "$f" ]] || continue
        m=$(stat -c %Y "$f" 2>/dev/null) || continue
        (( m > newest )) && newest=$m
    done
    echo "$newest"
}

# First LOOP: real time from whichever OUTCAR is newest; empty if none yet.
first_loop_time() {
    local best="" bestm=0 m f
    for f in "$ROOT"/OUTCAR "$ROOT"/*/OUTCAR; do
        [[ -f "$f" ]] || continue
        m=$(stat -c %Y "$f" 2>/dev/null) || continue
        (( m >= START && m > bestm )) && { bestm=$m; best="$f"; }
    done
    [[ -n "$best" ]] && grep -m1 "LOOP:" "$best" 2>/dev/null | awk '{print $7}'
}

job_running() {
    [[ -z "$JOB" ]] && return 0
    squeue -h -j "$JOB" -o %T 2>/dev/null | grep -q RUNNING
}

abort() {
    log "ABORT on $NODE (job $JOB): $1"

    local excl=""
    [[ -f "$BAD_LIST" ]] && excl=$(<"$BAD_LIST")
    [[ -f "$ROOT/.guard_excluded" ]] && excl="${excl:+$excl,}$(<"$ROOT/.guard_excluded")"
    [[ ",$excl," == *",$NODE,"* ]] || excl="${excl:+$excl,}$NODE"
    excl=$(tr ',' '\n' <<<"$excl" | grep -v '^$' | sort -u | paste -sd,)
    echo "$excl" > "$ROOT/.guard_excluded"

    local n=0
    [[ -f "$ROOT/.guard_attempts" ]] && n=$(<"$ROOT/.guard_attempts")
    n=$((n + 1)); echo "$n" > "$ROOT/.guard_attempts"

    if (( n <= MAX_RETRIES )) && [[ -f "$ROOT/$JOBSCRIPT" ]]; then
        log "resubmitting (attempt $n/$MAX_RETRIES), excluding: $excl"
        ( cd "$ROOT" && sbatch --exclude="$excl" "$JOBSCRIPT" ) >> "$LOG" 2>&1
    else
        log "not resubmitting (attempt $n, limit $MAX_RETRIES, jobscript=$ROOT/$JOBSCRIPT)"
    fi

    [[ -n "$JOB" ]] && scancel "$JOB"
    exit 1
}

log "watching $ROOT on $NODE (job $JOB); max_step=${MAX_STEP}s stall=${STALL_TIMEOUT}s"

# ---- stage A: wait for VASP to write something of its own -------------------
while :; do
    job_running || { log "job left RUNNING before VASP started; standing down"; exit 0; }
    (( $(newest OSZICAR) >= START )) && break
    (( $(date +%s) - START > STARTUP_TIMEOUT )) && \
        abort "VASP produced no output within ${STARTUP_TIMEOUT}s of job start"
    sleep "$POLL"
done
LOOP_START=$(date +%s)
log "stage B: VASP is writing; first SCF step must land within ${FIRST_LOOP_TIMEOUT}s"

# ---- stage B: the first SCF step --------------------------------------------
while :; do
    job_running || { log "job left RUNNING during stage B; standing down"; exit 0; }
    t=$(first_loop_time)
    if [[ -n "${t:-}" ]]; then
        if awk -v a="$t" -v m="$MAX_STEP" 'BEGIN{exit !(a > m)}'; then
            abort "first SCF step took ${t}s (limit ${MAX_STEP}s)"
        fi
        log "healthy: first SCF step ${t}s on $NODE"
        break
    fi
    (( $(date +%s) - LOOP_START > FIRST_LOOP_TIMEOUT )) && \
        abort "no SCF step completed within ${FIRST_LOOP_TIMEOUT}s of VASP starting"
    sleep "$POLL"
done

# ---- stage C: keep watching for a mid-run stall -----------------------------
log "stage C: watching for stalls (no OSZICAR progress for ${STALL_TIMEOUT}s)"
while :; do
    sleep "$POLL"
    job_running || { log "job finished or was cancelled; standing down"; exit 0; }
    m=$(newest OSZICAR); (( m == 0 )) && continue
    quiet=$(( $(date +%s) - m ))
    (( quiet > STALL_TIMEOUT )) && abort "no SCF progress for ${quiet}s (limit ${STALL_TIMEOUT}s)"
done
