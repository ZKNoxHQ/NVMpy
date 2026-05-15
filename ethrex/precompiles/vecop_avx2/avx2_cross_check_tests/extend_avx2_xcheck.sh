#!/usr/bin/env bash
set -euo pipefail

# ======================================================================
# extend_avx2_xcheck.sh
#
# Apply A: extend the Rust↔AVX2 cross-check test in vecop.rs.
# Adds ~20 bit-exact comparison tests for ADD/SUB/MUL/REPEAT/RESHAPE/STACK
# across N=8..512, including the Falcon (q=12289) and KoalaBear (p=2130706433)
# moduli.
#
# Prerequisites: steps 1 and 2 already applied.
#
# Usage:
#   ./extend_avx2_xcheck.sh                          # default ETHREX_DIR
#   ETHREX_DIR=/custom/path ./extend_avx2_xcheck.sh
#   ./extend_avx2_xcheck.sh --undo
# ======================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ETHREX_DIR="${ETHREX_DIR:-$HOME/Desktop/github/ethrex}"
MODE="${1:-}"

VECOP_RS="$ETHREX_DIR/crates/vm/levm/src/vecop.rs"

CYAN='\033[0;36m'; GREEN='\033[0;32m'; RED='\033[0;31m'
YELLOW='\033[0;33m'; BOLD='\033[1m'; NC='\033[0m'
info()  { echo -e "${CYAN}[INFO]${NC}  $*"; }
ok()    { echo -e "${GREEN}[ OK ]${NC}  $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
fail()  { echo -e "${RED}[FAIL]${NC}  $*"; exit 1; }

echo ""
echo -e "${BOLD}======================================================${NC}"
echo -e "${BOLD}  Apply A — Rust↔AVX2 Cross-Check Test Suite${NC}"
echo -e "${BOLD}======================================================${NC}"
echo "  ethrex dir: $ETHREX_DIR"
echo "  vecop.rs:   $VECOP_RS"
echo ""

[ -f "$VECOP_RS" ] || fail "vecop.rs not found — apply steps 1 and 2 first"
grep -q "fn run_general" "$VECOP_RS" || fail "vecop.rs does not have run_general — apply step 2 first"

if [ "$MODE" = "--undo" ]; then
    info "Reverting cross-check tests via git"
    (cd "$ETHREX_DIR" && git checkout -- crates/vm/levm/src/vecop.rs) \
        && ok "vecop.rs restored from git" \
        || fail "Could not revert via git"
    exit 0
fi

info "Inserting cross-check tests"
python3 "$SCRIPT_DIR/extend_avx2_xcheck.py" "$VECOP_RS"

echo ""
info "Building with --features vecop_avx2"
cd "$ETHREX_DIR"
cargo build -p ethrex-levm --features vecop_avx2 2>&1 | tail -3
ok "Build passes"

echo ""
info "Running cross-check tests (filter: xc_)"
cargo test -p ethrex-levm --features vecop_avx2 xc_ 2>&1 | tail -30

echo ""
info "Running full vecop test suite"
cargo test -p ethrex-levm vecop --features vecop_avx2 2>&1 | tail -5

echo ""
ok "Done. The dispatcher is now exhaustively bit-exact-validated for"
ok "ADD/SUB/MUL/REPEAT/RESHAPE/STACK across N=8..512 and Falcon+KoalaBear moduli."
