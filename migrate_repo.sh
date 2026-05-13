#!/usr/bin/env bash
# =============================================================================
# migrate_repo.sh — Migrate NVMpy/ to clean architecture.
# Usage:
#   ./migrate_repo.sh             # dry-run (preview only, no changes)
#   ./migrate_repo.sh --apply     # actually move/delete things
# =============================================================================
set -euo pipefail

DRY_RUN=true
if [ "${1:-}" = "--apply" ]; then
    DRY_RUN=false
fi

REPO="${PWD}"
G='\033[0;32m'; R='\033[0;31m'; C='\033[0;36m'; B='\033[1m'; N='\033[0m'
Y='\033[1;33m'

info()   { echo -e "  ${C}..${N}  $1"; }
moved()  { echo -e "  ${G}MV${N}  $1"; }
removed(){ echo -e "  ${R}RM${N}  $1"; }
section(){ echo ""; echo -e "${B}── $1 ──${N}"; }

do_mv() {
    local src="$1" dst="$2"
    [ -e "$src" ] || { info "skip (missing): $src"; return 0; }
    moved "$src → $dst"
    if ! $DRY_RUN; then
        mkdir -p "$(dirname "$dst")"
        # Use git mv if in git repo, else regular mv
        if git rev-parse --git-dir &>/dev/null; then
            git mv "$src" "$dst" 2>/dev/null || mv "$src" "$dst"
        else
            mv "$src" "$dst"
        fi
    fi
}

do_rm() {
    local target="$1"
    [ -e "$target" ] || return 0
    removed "$target"
    if ! $DRY_RUN; then
        if git rev-parse --git-dir &>/dev/null && git ls-files --error-unmatch "$target" &>/dev/null; then
            git rm -rf "$target" >/dev/null 2>&1 || rm -rf "$target"
        else
            rm -rf "$target"
        fi
    fi
}

do_mkdir() {
    [ -d "$1" ] && return 0
    info "mkdir $1"
    $DRY_RUN || mkdir -p "$1"
}

if $DRY_RUN; then
    echo -e "${Y}DRY RUN${N} — no changes will be applied. Re-run with --apply to execute."
else
    echo -e "${R}APPLY MODE${N} — changes will be made. Press Ctrl-C in 3s to cancel..."
    sleep 3
fi

[ -f "Makefile" ] || { echo "Not at NVMpy root (no Makefile found)"; exit 1; }

# ─── Step 1: Top-level structure ─────────────────────────────────────────────
section "Step 1 : Create new top-level directories"
do_mkdir eips
do_mkdir scripts
do_mkdir reference
do_mkdir kat
do_mkdir precompile/tests
do_mkdir opcode/solidity
do_mkdir solidity/src/falcon
do_mkdir solidity/src/dilithium
do_mkdir solidity/src/ethfalcon
do_mkdir solidity/src/debug

# ─── Step 2: Remove garbage ───────────────────────────────────────────────────
section "Step 2 : Remove leftover packages (already merged in solidity/src)"
do_rm dilithium_compare_pkg
do_rm dilithium_diagnostic_pkg
do_rm dilithium_falcon_port
do_rm dilithium_final_pkg
do_rm dilithium_yul_validate
do_rm single_vecop_pkg
do_rm solidity/vecop_isolated_pkg
do_rm solidity/dilithium_vecop_pkg
do_rm solidity/dilithium_vecop_fix

section "Step 2b : Remove duplicate script/doc dirs"
do_rm falcon_kat_fix
do_rm falcon_nist_doc
do_rm falcon_nist_doc_v2
do_rm kat_count_fix
do_rm makefile_all
do_rm makefile_all_fixed
do_rm makefile_all_full
do_rm ecrecover_bench_fix
do_rm nvmpy_patch

section "Step 2c : Remove build artifacts (regeneratable)"
do_rm solidity/out
do_rm solidity/cache
do_rm SHAKE/solidity/out
do_rm SHAKE/solidity/cache
do_rm __pycache__
do_rm falcon_port/__pycache__
do_rm precompile/calibration/__pycache__ 2>/dev/null
do_rm solidity/src_back.zip
do_rm lsrepo.txt
do_rm precompile/lsrepo.txt

section "Step 2d : Remove versioned bench outputs"
do_rm bench_chain8.sh.bak 2>/dev/null
do_rm bench_pure_go.txt
do_rm bench_results.txt
do_rm precompile/calibration_avx2.txt
do_rm precompile/calibration_purego.txt
do_rm precompile/calibration_result.txt
do_rm precompile/vecop_calib.txt
do_rm precompile/ecrecover_bench.txt

section "Step 2e : Empty directories"
do_rm NVMpy_git

# ─── Step 3: Move EIPs ────────────────────────────────────────────────────────
section "Step 3 : Move EIPs/ → eips/"
if [ -d "EIPs" ]; then
    for f in EIPs/*; do
        [ -e "$f" ] && do_mv "$f" "eips/$(basename "$f")"
    done
    do_rm EIPs
fi

# ─── Step 4: SHAKE → shake/ ──────────────────────────────────────────────────
section "Step 4 : SHAKE → shake (lowercase)"
[ -d "SHAKE" ] && do_mv SHAKE shake

# ─── Step 5: Rearrange Solidity contracts ────────────────────────────────────
section "Step 5 : Group Solidity contracts by domain"
# Falcon
for f in FalconNTT_Fwd.sol FalconNTT_Inv.sol FalconNTT_Packed.sol FalconNTT_Yul.sol; do
    [ -f "solidity/src/$f" ] && do_mv "solidity/src/$f" "solidity/src/falcon/$f"
done
# Dilithium
for f in DilithiumNTT_Fwd.sol DilithiumNTT_Inv.sol DilithiumNTT_Packed.sol DilithiumNTT_Yul.sol; do
    [ -f "solidity/src/$f" ] && do_mv "solidity/src/$f" "solidity/src/dilithium/$f"
done
# Ethfalcon (signature scheme using Falcon NTT)
for f in ZKNOX_ethfalcon_NVMpy.sol ZKNOX_HashToPoint_NVMpy.sol ZKNOX_NTT_NVMpy_Fast.sol; do
    [ -f "solidity/src/$f" ] && do_mv "solidity/src/$f" "solidity/src/ethfalcon/$f"
done
# Debug / test instrumentation
for f in CompareVecopYul.sol SingleVecopCall.sol VecOpBench.sol Chain8.sol; do
    [ -f "solidity/src/$f" ] && do_mv "solidity/src/$f" "solidity/src/debug/$f"
done

# falcon_nist/ already exists as a subdirectory in solidity/src/ — leave it

# ─── Step 6: Move opcode artifacts to opcode/ ────────────────────────────────
section "Step 6 : Consolidate opcode/"
do_mv precompile/instructions_vecop.go opcode/instructions_vecop.go
if [ -d "solidity2/src" ]; then
    for f in solidity2/src/*; do
        [ -e "$f" ] && do_mv "$f" "opcode/solidity/$(basename "$f")"
    done
    do_rm solidity2
fi

# ─── Step 7: Consolidate KAT ─────────────────────────────────────────────────
section "Step 7 : Consolidate KAT (falcon_kat/ → kat/)"
if [ -d "falcon_kat" ]; then
    [ -f "falcon_kat/test_falcon_nist_kat.sh" ] && do_mv falcon_kat/test_falcon_nist_kat.sh scripts/test_falcon_nist_kat.sh
    [ -f "falcon_kat/baseline/ZKNOX_falcon_encodings.sol" ] && do_mv falcon_kat/baseline/ZKNOX_falcon_encodings.sol kat/ZKNOX_falcon_encodings.sol
    [ -f "falcon_kat/falcon_port/falcon512-KAT.rsp" ] && do_mv falcon_kat/falcon_port/falcon512-KAT.rsp kat/falcon512-KAT.rsp
    [ -f "falcon_kat/test/ZKNOX_falcon_NVMpy_KATWrapper.sol" ] && do_mv falcon_kat/test/ZKNOX_falcon_NVMpy_KATWrapper.sol kat/ZKNOX_falcon_NVMpy_KATWrapper.sol
    # falcon_nist/ is empty
    do_rm falcon_kat
fi

# Move JSON test vectors from falcon_port/ to kat/
for f in test_vectors_nist_falcon.json test_vectors_nist_h2p.json test_vectors_all.json testVector0.json halfmul_vectors.json; do
    [ -f "falcon_port/$f" ] && do_mv "falcon_port/$f" "kat/$f"
done
# Move KAT rsp too
[ -f "falcon_port/falcon512-KAT.rsp" ] && do_mv falcon_port/falcon512-KAT.rsp kat/falcon512-KAT.rsp
# (deduplicate if both kat/falcon512-KAT.rsp and source existed — handled by mkdir -p)

# ─── Step 8: Reference Python code ────────────────────────────────────────────
section "Step 8 : Python reference → reference/"
for f in ntt_reference.py ntt_numpy_crosscheck.py ntt_optimized_check.py; do
    [ -f "$f" ] && do_mv "$f" "reference/$f"
done
[ -d "falcon_port" ] && do_mv falcon_port reference/falcon_port

# ─── Step 9: All test_*.sh and bench_*.sh to scripts/ ────────────────────────
section "Step 9 : All scripts → scripts/"
for f in test_compare.sh test_dilithium.sh test_ethfalcon_nvmpy.sh \
         test_falcon_nist_kat.sh test_falcon_nvmpy.sh test_h2p_nist.sh \
         test_opcode.sh test_permute.sh test_precompile.sh \
         test_python_crosscheck.sh test_reshapentt.sh test_single_vecop.sh \
         benchmark.sh bench_chain8.sh calibrate.sh rebuild_and_test.sh \
         run_compare.sh run_packed.sh gasview.sh gen_default_gas.sh; do
    [ -f "$f" ] && do_mv "$f" "scripts/$f"
done

# ─── Step 10: Move precompile test files to tests/ ───────────────────────────
section "Step 10 : Group precompile tests"
for f in contracts_vecop_test.go contracts_vecop_ntt_test.go \
         contracts_vecop_bench_test.go contracts_vecop_cbench_test.go \
         calibration_bench_test.go ecrecover_bench_test.go \
         nvmpy_ntt_test.c; do
    [ -f "precompile/$f" ] && do_mv "precompile/$f" "precompile/tests/$f"
done
[ -d "precompile/nvmpy_test" ] && do_mv "precompile/nvmpy_test" "precompile/tests/nvmpy_test"

# ─── Step 11: .gitignore ──────────────────────────────────────────────────────
section "Step 11 : Write .gitignore"
GITIGNORE='# Build artifacts
out/
cache/
__pycache__/
*.pyc

# Bench outputs (regeneratable)
*_bench.txt
calibration_*.txt
vecop_calib.txt
bench_*.txt
geth_report.txt

# Backups
*.zip
*.bak
*_back.*

# IDE
.vscode/
.idea/
'
if $DRY_RUN; then
    info "Would write .gitignore (preview):"
    echo "$GITIGNORE" | sed 's/^/      /'
else
    echo "$GITIGNORE" > .gitignore
    info "Wrote .gitignore"
fi

# ─── Done ────────────────────────────────────────────────────────────────────
echo ""
if $DRY_RUN; then
    echo -e "${Y}DRY RUN COMPLETE${N} — re-run with --apply to execute."
else
    echo -e "${G}MIGRATION COMPLETE${N}"
    echo "Next steps:"
    echo "  1. Update Makefile paths: scripts/test_*.sh, eips/eip-*.md"
    echo "  2. Update test scripts that reference moved files (e.g. solidity/src/FalconNTT_*.sol → solidity/src/falcon/...)"
    echo "  3. Update foundry.toml if needed (remappings)"
    echo "  4. Commit the changes"
fi
