#!/usr/bin/env bash
# Relax NODE (round_N) on its own: used when a branch job ran out of walltime during the relax.
source "$DH/job_common.sh"
source "$DH/relax_loop.sh"
"$DH/downhill.sh" next "$NODE"          # findsym + phonon setup here; phonons submitted by advance
