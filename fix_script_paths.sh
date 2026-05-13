#!/usr/bin/env bash
# =============================================================================
# fix_script_paths.sh — Adjust scripts/*.sh for new layout after migrate_repo.sh
#
# Changes applied to every script in scripts/:
#  1. SCRIPT_DIR now points to repo ROOT (one level up from scripts/)
#  2. Reference to SHAKE/ → shake/ (lowercase)
#  3. Reference to EIPs/ → eips/ (lowercase)
#
# Also adjusts Makefile to invoke scripts/test_*.sh.
#
# Usage:
#   ./fix_script_paths.sh             # dry-run (preview)
#   ./fix_script_paths.sh --apply
# =============================================================================
set -uo pipefail

DRY_RUN=true
[ "${1:-}" = "--apply" ] && DRY_RUN=false

G='\033[0;32m'; R='\033[0;31m'; C='\033[0;36m'; B='\033[1m'; Y='\033[1;33m'; N='\033[0m'
info()  { echo -e "  ${C}..${N}  $1"; }
patch() { echo -e "  ${G}PATCH${N}  $1"; }

[ -d "scripts" ] || { echo "Not at NVMpy root"; exit 1; }

if $DRY_RUN; then
    echo -e "${Y}DRY RUN${N} — no changes will be applied. Re-run with --apply to execute."
else
    echo -e "${R}APPLY MODE${N}"
fi

echo ""
echo -e "${B}── Patch scripts/*.sh ──${N}"

# Pattern 1: SCRIPT_DIR line — make it point to repo root (one level UP from script location)
OLD_SCRIPT_DIR='SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"'
NEW_SCRIPT_DIR='SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"'

# Pattern 2-3: case-sensitive directory renames
declare -A renames=(
    ['/SHAKE/']='/shake/'
    ['"SHAKE/contracts_shake.go"']='"shake/contracts_shake.go"'
    ['/EIPs/']='/eips/'
)

for f in scripts/*.sh; do
    [ -f "$f" ] || continue
    changes=0

    # Use a temp file for safe in-place editing
    tmp="${f}.tmp"
    cp "$f" "$tmp"

    if grep -qF "$OLD_SCRIPT_DIR" "$tmp"; then
        if $DRY_RUN; then
            patch "$f : SCRIPT_DIR → repo root"
        else
            sed -i "s|$(echo "$OLD_SCRIPT_DIR" | sed 's:[][\\/.^$*]:\\&:g')|$(echo "$NEW_SCRIPT_DIR" | sed 's:[\\/&]:\\&:g')|g" "$tmp"
        fi
        changes=$((changes+1))
    fi

    for old in "${!renames[@]}"; do
        new="${renames[$old]}"
        if grep -qF "$old" "$tmp"; then
            if $DRY_RUN; then
                patch "$f : $old → $new"
            else
                # Escape special characters for sed
                old_esc=$(printf '%s\n' "$old" | sed 's:[][\\/.^$*]:\\&:g')
                new_esc=$(printf '%s\n' "$new" | sed 's:[\\/&]:\\&:g')
                sed -i "s|${old_esc}|${new_esc}|g" "$tmp"
            fi
            changes=$((changes+1))
        fi
    done

    if [ $changes -gt 0 ]; then
        if ! $DRY_RUN; then
            mv "$tmp" "$f"
            chmod +x "$f"
        else
            rm -f "$tmp"
        fi
    else
        rm -f "$tmp"
        info "$f : no changes needed"
    fi
done

echo ""
echo -e "${B}── Patch Makefile ──${N}"

# Makefile targets often invoke ./test_*.sh — change to ./scripts/test_*.sh
if grep -E '\./test_[a-z_]+\.sh' Makefile >/dev/null 2>&1; then
    if $DRY_RUN; then
        patch "Makefile : ./test_*.sh → ./scripts/test_*.sh"
        grep -E '\./test_[a-z_]+\.sh' Makefile | head -5
    else
        sed -i -E 's|(\s|^|\")(\./)?(test_[a-z_]+\.sh)|\1\./scripts/\3|g' Makefile
    fi
else
    info "Makefile : no ./test_*.sh references found"
fi

# Same for other scripts that might be invoked from Makefile
for s in benchmark.sh calibrate.sh rebuild_and_test.sh gasview.sh gen_default_gas.sh \
         run_compare.sh run_packed.sh bench_chain8.sh; do
    if grep -E "(\./|\")$s" Makefile >/dev/null 2>&1; then
        if $DRY_RUN; then
            patch "Makefile : $s → scripts/$s"
        else
            sed -i -E "s|(\\s|^|\")(\\./)?$s|\\1./scripts/$s|g" Makefile
        fi
    fi
done

echo ""
if $DRY_RUN; then
    echo -e "${Y}DRY RUN COMPLETE${N} — re-run with --apply to execute."
else
    echo -e "${G}PATCHING COMPLETE${N}"
    echo ""
    echo "Test now:"
    echo "  make test_precompile 2>&1 | head -20"
fi
