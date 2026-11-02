#!/usr/bin/env bash
# lib/mesh_lib.sh
# Shared helpers for scale-sweep / mesh scripts: turning a "spec" into a list of
# scale factors, and walltime arithmetic (OUTCAR timing -> SLURM -t strings).
#
# Usage (from another script, after sourcing lib/slurm_defaults.sh):
#   source "${SCRIPT_DIR}/../../lib/mesh_lib.sh"

# ---------------------------------------------------------------------------
# gen_values SPEC [DECIMALS]
# SPEC is either a literal list ("0.98 1.0 1.02") or a range "start:stop:step".
# Emits one value per line, rounded to DECIMALS places (default 2), ranges
# ascending. Callers reorder if they need descending.
# ---------------------------------------------------------------------------
gen_values() {
    local spec="$1" dec="${2:-2}"
    local p; p=$(awk -v d="$dec" 'BEGIN{printf "%d", 10^d}')
    if [[ "$spec" == *:* ]]; then
        IFS=':' read -r a b s <<< "$spec"
        awk -v a="$a" -v b="$b" -v s="$s" -v p="$p" 'BEGIN{
            if (s == 0) { printf "%g\n", int(a*p + (a<0?-0.5:0.5))/p; exit }
            n=int((b-a)/s + 0.5);
            for(i=0;i<=n;i++){ v=a+i*s; v=int(v*p + (v<0?-0.5:0.5))/p; printf "%g\n", v }
        }'
    else
        local x; for x in $spec; do
            awk -v v="$x" -v p="$p" 'BEGIN{printf "%g\n", int(v*p + (v<0?-0.5:0.5))/p}'
        done
    fi
}

# ---------------------------------------------------------------------------
# pct_scales SPAN_PCT STEP_PCT [DECIMALS]
# Scale factors centred on the unscaled structure: 1 +/- SPAN_PCT percent in
# steps of STEP_PCT percent, so 1 is always in the list and the mesh is
# symmetric. DECIMALS defaults to whatever the step needs (2 for steps >= 1%,
# 3 down to 0.1%, else 4). Warns on stderr if the span is not a whole number of
# steps (the mesh then stops at the last whole step inside the span).
#   pct_scales 2 1   ->  0.98 0.99 1 1.01 1.02
# ---------------------------------------------------------------------------
pct_scales() {
    local dec="${3:-}"
    if [[ -z "$dec" ]]; then                 # decimals the step needs, exactly:
        local frac="${2#*.}"                 # digits after the point in STEP_PCT,
        [[ "$2" == *.* ]] || frac=""         # +2 because a percent is /100
        dec=$(( ${#frac} + 2 ))
    fi
    awk -v span="$1" -v st="$2" -v dec="$dec" 'BEGIN{
        if (span < 0) span = -span
        if (st < 0)   st   = -st
        p = 10^dec
        if (span == 0 || st == 0) { print 1; exit }
        n = int(span/st + 1e-9)
        if (n*st < span - 1e-9)
            printf "WARNING: %g%% span is not a whole number of %g%% steps — using +/-%g%%\n",
                   span, st, n*st > "/dev/stderr"
        for (k = -n; k <= n; k++) {
            v = 1 + k*st/100
            v = int(v*p + (v<0?-0.5:0.5))/p
            printf "%g\n", v
        }
    }'
}

# ---------------------------------------------------------------------------
# hms_to_secs STR   — "HH:MM:SS", "D-HH:MM:SS", "MM:SS" or a plain number of
#                     seconds -> integer seconds on stdout.
# secs_to_hms SECS  — seconds (float ok) -> "HH:MM:SS", rounded up.
# ---------------------------------------------------------------------------
hms_to_secs() {
    local t="$1" d=0
    [[ "$t" == *-* ]] && { d="${t%%-*}"; t="${t#*-}"; }
    awk -F: -v d="$d" '{
        if (NF == 3)      s = $1*3600 + $2*60 + $3
        else if (NF == 2) s = $1*60 + $2
        else              s = $1
        printf "%d\n", s + d*86400
    }' <<< "$t"
}

secs_to_hms() {
    awk -v s="$1" 'BEGIN{
        s = int(s + 0.999999);
        printf "%02d:%02d:%02d\n", int(s/3600), int((s%3600)/60), s%60
    }'
}

# ---------------------------------------------------------------------------
# outcar_elapsed FILE — wall time of a finished VASP run, in seconds, from the
# last "Elapsed time (sec):" line (same field vasp_timer.sh sums). Prints
# nothing and returns 1 if the OUTCAR has no timing block (run unfinished).
# ---------------------------------------------------------------------------
outcar_elapsed() {
    local t
    t=$(grep "Elapsed time (sec):" "$1" 2>/dev/null | tail -1 | awk '{print $4}')
    [[ -n "$t" ]] || return 1
    echo "$t"
}
