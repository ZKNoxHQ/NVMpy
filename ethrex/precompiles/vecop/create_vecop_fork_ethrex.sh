#!/usr/bin/env bash
set -euo pipefail

# ======================================================================
# create_vecop_fork_ethrex.sh
#
# Creates an ethrex fork with the VECOP precompile at address 0x20.
# Equivalent of create_vecop_fork.sh (geth) but for ethrex (Rust).
#
# Default paths (override via env or positional args):
#   ETHREX_DIR = /home/reno/Desktop/github/ethrex
#   REX_DIR    = /home/reno/Desktop/github/rex   (informational, not patched in step 1)
#
# Usage:
#   ./create_vecop_fork_ethrex.sh                          # apply (pure Rust)
#   ./create_vecop_fork_ethrex.sh /path/to/ethrex          # custom ethrex path
#   ./create_vecop_fork_ethrex.sh /path/to/ethrex --check  # dry-run
#   ./create_vecop_fork_ethrex.sh /path/to/ethrex --undo   # revert
#   ./create_vecop_fork_ethrex.sh /path/to/ethrex --avx2   # (step 2 — not yet implemented)
#
# Requirements: python3, awk, sed
# ======================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ETHREX_DIR="${1:-${ETHREX_DIR:-/home/reno/Desktop/github/ethrex}}"
MODE="${2:-}"

LEVM_SRC="$ETHREX_DIR/crates/vm/levm/src"
PRECOMPILES_RS="$LEVM_SRC/precompiles.rs"

CYAN='\033[0;36m'; GREEN='\033[0;32m'; RED='\033[0;31m'
YELLOW='\033[0;33m'; BOLD='\033[1m'; NC='\033[0m'
info()  { echo -e "${CYAN}[INFO]${NC}  $*"; }
ok()    { echo -e "${GREEN}[ OK ]${NC}  $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
fail()  { echo -e "${RED}[FAIL]${NC}  $*"; exit 1; }

echo ""
echo -e "${BOLD}======================================================${NC}"
echo -e "${BOLD}  VECOP Precompile -- Ethrex Fork (Rust)${NC}"
echo -e "${BOLD}======================================================${NC}"
echo "  ethrex dir: $ETHREX_DIR"
echo "  address:    0x20"
echo "  mode:       ${MODE:---pure-rust (default)}"
echo ""

[ -f "$PRECOMPILES_RS" ] || fail "precompiles.rs not found at $PRECOMPILES_RS (wrong ethrex path?)"

# ======================================================================
# --undo
# ======================================================================
if [ "$MODE" = "--undo" ]; then
    info "Reverting VECOP changes in ethrex..."
    rm -f "$LEVM_SRC/vecop.rs" "$LEVM_SRC/vecop_gas.rs"
    ok "Removed vecop.rs and vecop_gas.rs"

    # Restore precompiles.rs via git if possible
    (cd "$ETHREX_DIR" && git checkout -- crates/vm/levm/src/precompiles.rs 2>/dev/null) \
        && ok "Restored precompiles.rs from git" \
        || warn "Could not restore precompiles.rs via git — you may need to undo manually"

    # Test file
    rm -f "$ETHREX_DIR/crates/vm/levm/tests/vecop_integration_test.rs"
    ok "Removed integration test"

    ok "Undo complete."
    exit 0
fi

# ======================================================================
# --check
# ======================================================================
if [ "$MODE" = "--check" ]; then
    info "Dry run — checking what would be done..."
    echo ""
    echo "  Would copy:"
    echo "    $SCRIPT_DIR/src/vecop.rs       → $LEVM_SRC/vecop.rs"
    echo "    $SCRIPT_DIR/src/vecop_gas.rs   → $LEVM_SRC/vecop_gas.rs"
    echo "    $SCRIPT_DIR/tests/vecop_integration_test.rs"
    echo "      → $ETHREX_DIR/crates/vm/levm/tests/vecop_integration_test.rs"
    echo ""
    echo "  Would patch $PRECOMPILES_RS:"
    echo "    1. Add 'mod vecop;' and 'mod vecop_gas;' after the existing 'use' block"
    echo "    2. Add 'use vecop::vecop;' at the same spot"
    echo "    3. Add 'pub const VECOP: Precompile = ...' after P256VERIFY"
    echo "    4. Push VECOP into the PRECOMPILES static list"
    echo "    5. Add dispatch entry in execute_precompile()"
    echo ""
    if grep -q 'pub const VECOP:' "$PRECOMPILES_RS" 2>/dev/null; then
        warn "VECOP already present in precompiles.rs — would skip patches"
    fi
    ok "Dry run complete. Remove --check to apply."
    exit 0
fi

# ======================================================================
# --avx2 (not implemented in step 1)
# ======================================================================
if [ "$MODE" = "--avx2" ]; then
    fail "AVX2 mode is step 2 of the porting plan and not yet implemented. \
Apply pure-Rust mode first (no flag), validate it, then run the upcoming \
avx2 enablement script."
fi

# ======================================================================
# Step 1: Copy source files
# ======================================================================
info "Step 1: Copying Rust source files"

mkdir -p "$ETHREX_DIR/crates/vm/levm/tests"

cp "$SCRIPT_DIR/src/vecop.rs"      "$LEVM_SRC/vecop.rs"
ok "vecop.rs (parser + pure-Rust kernel + dispatch fn)"

cp "$SCRIPT_DIR/src/vecop_gas.rs"  "$LEVM_SRC/vecop_gas.rs"
ok "vecop_gas.rs (calibrated gas table)"

cp "$SCRIPT_DIR/tests/vecop_integration_test.rs" \
   "$ETHREX_DIR/crates/vm/levm/tests/vecop_integration_test.rs"
ok "vecop_integration_test.rs (end-to-end test against the precompile dispatcher)"

# ======================================================================
# Step 2: Patch precompiles.rs (via embedded Python for robustness)
# ======================================================================
info "Step 2: Patching $PRECOMPILES_RS"

if grep -q 'pub const VECOP:' "$PRECOMPILES_RS"; then
    warn "VECOP already in precompiles.rs — skipping patches (idempotent)"
else
    python3 "$SCRIPT_DIR/scripts/patch_precompiles.py" "$PRECOMPILES_RS"
    ok "Patched precompiles.rs in 5 places"
fi

echo ""
info "Patched sections (line numbers approximate):"
grep -n 'VECOP\|mod vecop' "$PRECOMPILES_RS" | head -10
echo ""

# ======================================================================
# Step 3: Build check
# ======================================================================
info "Step 3: Compile check (cargo check -p ethrex-levm)"
info "  (skip with NO_BUILD=1)"

if [ "${NO_BUILD:-0}" = "1" ]; then
    warn "Skipping build (NO_BUILD=1 set)"
else
    cd "$ETHREX_DIR"
    if command -v cargo >/dev/null 2>&1; then
        if cargo check -p ethrex-levm 2>&1 | tail -5; then
            ok "ethrex-levm compiles with VECOP"
        else
            fail "Compilation failed — inspect output above"
        fi
    else
        warn "cargo not found in PATH — skipping build check"
    fi
fi

echo ""
echo -e "${BOLD}======================================================${NC}"
echo -e "${BOLD}  VECOP installed in ethrex at address 0x20${NC}"
echo -e "${BOLD}======================================================${NC}"
echo ""
echo "Next steps:"
echo "  1. Run the unit tests:"
echo "       cd $ETHREX_DIR && cargo test -p ethrex-levm vecop"
echo "  2. Run the integration test:"
echo "       cd $ETHREX_DIR && cargo test -p ethrex-levm --test vecop_integration_test"
echo "  3. Start a dev node:"
echo "       cd $ETHREX_DIR && make dev"
echo "  4. From a Solidity contract, staticcall 0x20 (see README.md for ABI)"
echo ""
