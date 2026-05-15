#!/usr/bin/env bash
set -euo pipefail

# ======================================================================
# create_shake_precompile_ethrex.sh
#
# Install the SHAKE-256 precompile at address 0x21 on ethrex.
# Falcon-NIST verification needs this — it calls staticcall(0x21, ...)
# from `_hashToPointNIST_inline`.
#
# Uses the `sha3 = "0.10.8"` crate already in ethrex-levm's dependencies
# (no FFI, no feature flag, no AVX2 binding needed for step 1).
#
# Prerequisite: VECOP precompile already installed (recommended but not
# strictly required — the patcher works either way).
#
# Usage:
#   ./create_shake_precompile_ethrex.sh
#   ETHREX_DIR=/custom/path ./create_shake_precompile_ethrex.sh
#   ./create_shake_precompile_ethrex.sh --check
#   ./create_shake_precompile_ethrex.sh --undo
# ======================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

ETHREX_DIR="${ETHREX_DIR:-$HOME/Desktop/github/ethrex}"
MODE=""
for arg in "$@"; do
    case "$arg" in
        --check|--undo) MODE="$arg" ;;
        --*)            echo "Unknown flag: $arg" >&2; exit 2 ;;
        *)              ETHREX_DIR="$arg" ;;
    esac
done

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
echo -e "${BOLD}  SHAKE-256 Precompile -- Ethrex (Rust)${NC}"
echo -e "${BOLD}======================================================${NC}"
echo "  ethrex dir: $ETHREX_DIR"
echo "  address:    0x21"
echo "  mode:       ${MODE:-(apply)}"
echo ""

[ -f "$PRECOMPILES_RS" ] || fail "precompiles.rs not found in $ETHREX_DIR"

# ----- --undo -----
if [ "$MODE" = "--undo" ]; then
    info "Reverting SHAKE precompile..."
    rm -f "$LEVM_SRC/shake_precompile.rs"
    (cd "$ETHREX_DIR" && git checkout -- \
        crates/vm/levm/src/precompiles.rs \
        crates/vm/levm/src/lib.rs 2>/dev/null) \
        && ok "Restored precompiles.rs and lib.rs from git" \
        || warn "Could not restore via git — undo manually if needed"
    ok "SHAKE precompile removed (VECOP, if any, is preserved)"
    exit 0
fi

# ----- --check -----
if [ "$MODE" = "--check" ]; then
    info "Dry run — would do the following:"
    echo ""
    echo "  Install Rust file:"
    echo "    $SCRIPT_DIR/src/shake_precompile.rs → $LEVM_SRC/shake_precompile.rs"
    echo ""
    echo "  Patch (via Python):"
    echo "    $LEVM_SRC/lib.rs           (1 module declaration)"
    echo "    $LEVM_SRC/precompiles.rs   (5 insertions)"
    echo ""
    if grep -q "pub const SHAKE_PRECOMPILE:" "$PRECOMPILES_RS" 2>/dev/null; then
        warn "SHAKE_PRECOMPILE already present — would skip patches"
    fi
    if ! grep -q "pub const VECOP:" "$PRECOMPILES_RS" 2>/dev/null; then
        warn "VECOP precompile not present — SHAKE will be installed alone (still works)"
    fi
    ok "Dry run complete. Remove --check to apply."
    exit 0
fi

# ----- Apply -----
info "Step 1/3: Installing Rust source"
cp "$SCRIPT_DIR/src/shake_precompile.rs" "$LEVM_SRC/shake_precompile.rs"
ok "shake_precompile.rs"

info "Step 2/3: Patching precompiles.rs and lib.rs"
python3 "$SCRIPT_DIR/scripts/patch_precompiles_for_shake.py" "$PRECOMPILES_RS"

echo ""
info "Inserted artifacts (showing first 6 matches):"
grep -n "shake_precompile\|SHAKE_PRECOMPILE" "$PRECOMPILES_RS" "$LEVM_SRC/lib.rs" | head -6
echo ""

if [ "${NO_BUILD:-0}" = "1" ]; then
    warn "Step 3/3 skipped (NO_BUILD=1)"
else
    info "Step 3/3: cargo check -p ethrex-levm"
    cd "$ETHREX_DIR"
    if command -v cargo >/dev/null; then
        cargo check -p ethrex-levm 2>&1 | tail -5 || fail "compile failed — inspect output above"
        ok "ethrex-levm compiles with SHAKE-256"
    else
        warn "cargo not in PATH — skipping build"
    fi
fi

echo ""
echo -e "${BOLD}======================================================${NC}"
echo -e "${BOLD}  SHAKE-256 installed at address 0x21${NC}"
echo -e "${BOLD}======================================================${NC}"
echo ""
echo "Tests:"
echo "  cd $ETHREX_DIR"
echo "  cargo test -p ethrex-levm shake256                  # 11 unit tests"
echo ""
echo "Validation:"
echo "  - NIST FIPS 202 vectors: SHAKE-256('') and SHAKE-256('abc')"
echo "  - 448-bit and 896-bit NIST test vectors"
echo "  - XOF prefix consistency (essential for Falcon-NIST)"
echo "  - Gas accounting"
echo "  - Mode and length validation"
echo ""
