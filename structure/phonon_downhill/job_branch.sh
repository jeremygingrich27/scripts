#!/usr/bin/env bash
# One branch of the tree in one job: downhill scan along one direction, then relax its minimum.
#   NODE = the scan folder (scan_<irrep>_<group>) with start.POSCAR and pattern.npy.
#   scan_status.py decides every scan step; at the minimum the next round is made next to the scan,
#   relaxed here (relax_loop.sh), then `downhill.sh next` does findsym + the phonon setup.
#   The phonon displacements are their own job, submitted by `downhill.sh advance` (login node).
source "$DH/job_common.sh"
root=$(phase_root)
scan=$NODE
cd "$scan"

while true; do
    action=$(python3 "$DH/scan_status.py" . "$STEP" "$NPAST" | tee -a scan_status.log | tail -1)
    set -- $action
    case $1 in
        NEXT)  pt=$(printf "u_%.3f" "$2") ;;
        CHECK) pt=$(printf "check_u_%.4f" "$2") ;;
        MIN)   break ;;
        NOMIN) stop_branch "scan: lowest energy at u = 0, not downhill" ;;
        HALT)  shift; stop_branch "scan: $*" ;;
        *)     stop_branch "scan: unexpected scan_status output '$action'" ;;
    esac

    if (( $(minutes_left) < SP_MINUTES + 10 )); then out_of_time; exit 0; fi
    mkdir -p "$pt"
    python3 "$DH/make_scan_point.py" start.POSCAR pattern.npy "$2" "$pt/POSCAR"
    cp "$root/inputs/INCAR.sp" "$pt/INCAR"
    cp "$root/inputs/KPOINTS" "$root/inputs/POTCAR" "$pt/"
    cd "$pt"
    run_vasp || stop_branch "scan: VASP failed in $pt"
    python3 "$DH/check_moments.py" . "$MIN_MOMENT" || touch MOMENTS_LOST
    cd "$scan"
done

# the minimum seeds the next round, next to this scan
r=$(basename "$(dirname "$scan")"); r=${r#round_}
child=$scan/round_$(( r + 1 ))
mkdir -p "$child"
cp "$2/POSCAR" "$child/POSCAR"
echo "from $2" > "$child/SOURCE"
echo "$SLURM_JOB_ID" > "$child/JOBID"     # this job owns the relax: advance must not submit another

NODE=$child
source "$DH/relax_loop.sh"
"$DH/downhill.sh" next "$NODE"
