#!/usr/bin/env bash
# lib/vasp_variants.sh
# The SCF-variant table and the IBRION rule, in one place.
#
# Sourced by structure/make_run.sh and util/incar_nm_nou.sh so the two cannot
# drift apart. Add a variant here and both pick it up.
#
# Usage:
#   source "${SCRIPT_DIR}/../lib/vasp_variants.sh"
#   sigma=$(variant_sigma sigma005_e8)
#   IFS=$'\t' read -r ibrion reason < <(relax_ibrion nomag_noU sigma005_e8)

# ---------------------------------------------------------------------------
# SCF variants. The name is also the directory-name fragment, so it has to stay
# filesystem-safe: sigma<SIGMA without the dot>_e<EDIFF exponent>.
#
#   sigma005_e8   SIGMA 0.05  EDIFF 1E-8   the parent settings, use by default
#   sigma010_e7   SIGMA 0.10  EDIFF 1E-7   wider smearing; without U the system
#                                          is metallic (284 meV of smearing
#                                          entropy at 0.10 vs 79 at 0.05)
#
# Sigma-convergence sweep, EDIFF fixed at 1E-8 so only SIGMA moves:
#   sigma020_e8  sigma010_e8  sigma005_e8  sigma002_e8  sigma001_e8
# ---------------------------------------------------------------------------
# Production variants first, then the sigma-convergence sweep points. The
# sweep holds EDIFF at 1E-8 throughout so that only SIGMA varies -- mixing the
# two would confound a smearing effect with a convergence-threshold effect.
VASP_VARIANTS="sigma005_e8 sigma010_e7 sigma020_e8 sigma010_e8 sigma002_e8 sigma001_e8"

variant_valid() {
    case " ${VASP_VARIANTS} " in *" $1 "*) return 0 ;; *) return 1 ;; esac
}

variant_sigma() {
    case "$1" in
        sigma020_e8) echo "0.20" ;;
        sigma010_e7|sigma010_e8) echo "0.10" ;;
        sigma005_e8) echo "0.05" ;;
        sigma002_e8) echo "0.02" ;;
        sigma001_e8) echo "0.01" ;;
        *) echo "vasp_variants: unknown variant '$1'" >&2; return 1 ;;
    esac
}

variant_ediff() {
    case "$1" in
        sigma010_e7) echo "1E-7" ;;
        sigma020_e8|sigma010_e8|sigma005_e8|sigma002_e8|sigma001_e8) echo "1E-8" ;;
        *) echo "vasp_variants: unknown variant '$1'" >&2; return 1 ;;
    esac
}

# ---------------------------------------------------------------------------
# relax_ibrion ORDER VARIANT  ->  "<IBRION>\t<reason>"
#
# IBRION=2 (CG) everywhere, except a non-magnetic no-U relaxation at EDIFF 1E-8.
# There the ZBRENT line minimiser cannot bracket: without U the system is
# metallic, and EDIFFG=-1E-3 asks it to resolve energy differences that have
# fallen to the level of the SCF noise. Job 3426063 died exactly this way on
# 2026-09-10 ("ZBRENT: fatal error in bracketing"); restarting it with IBRION=1
# converged in 3 iterations. AF4 (3426065) ran IBRION=2 at the same settings
# and survived, so this is a propensity, not a certainty -- but 1 is the safe
# default for that corner.
# ---------------------------------------------------------------------------
relax_ibrion() {
    local order="$1" variant="$2"
    # Keyed on the EDIFF exponent, not the variant name: the failure comes from
    # asking the line search to resolve differences below the SCF noise, so any
    # threshold at 1E-8 or tighter is exposed, not just sigma005_e8.
    local exp; exp="$(variant_ediff "$variant" | sed 's/.*E-//')"
    if [[ "$order" == "nomag_noU" ]] && (( exp >= 8 )); then
        printf '1\tRMM-DIIS: IBRION=2 ZBRENT cannot bracket at EDIFF 1E-8 without U (job 3426063, 2026-09-10)\n'
    else
        printf '2\tCG (default for relaxations)\n'
    fi
}
