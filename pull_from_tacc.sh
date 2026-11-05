#!/usr/bin/env bash
# pull_from_tacc.sh — Sync research data from TACC $WORK to local machine
#
# Usage:
#   ./pull_from_tacc.sh              # sync everything
#   ./pull_from_tacc.sh relax_c     # sync a specific subdirectory
#
# $WORK/tCuO on LS6 is mirrored to ~/Research/Thesis/tCuO here.
#
# Pulls inputs, processed results, and large outputs (OUTCAR, vasprun.xml)
# from TACC $WORK. Run this after a batch of jobs completes.

set -euo pipefail

# "ls6" is the Host alias in ~/.ssh/config (user jerging27, ControlMaster). Going
# through the alias reuses an open `ssh ls6` session, so there is no second MFA
# prompt; the full hostname would bypass the shared connection.
TACC_HOST="ls6"

# Ask LS6 for $WORK rather than guessing: a hardcoded fallback path went stale
# (it pointed at 10070/... after the allocation changed). Fail loudly instead.
TACC_WORK="$(ssh "${TACC_HOST}" 'echo $WORK')" || TACC_WORK=""
if [[ "${TACC_WORK}" != /work/* ]]; then
    echo "Error: could not read \$WORK from ${TACC_HOST} (got '${TACC_WORK}')." >&2
    echo "Open a session first with: ssh ${TACC_HOST}" >&2
    exit 1
fi
TACC_RESEARCH="${TACC_HOST}:${TACC_WORK}/tCuO"

LOCAL_DIR="${HOME}/Research/Thesis/tCuO"

# Optional: sync only a subdirectory (e.g. relax_c)
SUBDIR="${1:-}"

# Files excluded from git but worth keeping locally for analysis
# (synced here but not committed to the Research git repo)
LARGE_OUTPUTS=(
    "--include=OUTCAR"
    "--include=vasprun.xml"
)

rsync -avz --progress \
    "${LARGE_OUTPUTS[@]}" \
    --exclude="CHGCAR" \
    --exclude="WAVECAR" \
    --exclude="CHG" \
    --exclude="DOSCAR" \
    --exclude="EIGENVAL" \
    --exclude="IBZKPT" \
    --exclude="PCDAT" \
    --exclude="PROCAR" \
    --exclude="XDATCAR" \
    --exclude="TMPCAR" \
    --exclude="POTCAR" \
    --exclude="*.tar.gz" \
    --exclude="*.tar.bz2" \
    --exclude="__pycache__/" \
    --exclude="*.pyc" \
    "${TACC_RESEARCH}/${SUBDIR:+${SUBDIR%/}/}" \
    "${LOCAL_DIR}/${SUBDIR:+${SUBDIR%/}/}"

echo ""
echo "Sync complete. To commit new inputs/results to git:"
echo "  cd ~/Research && git add -p && git commit"
