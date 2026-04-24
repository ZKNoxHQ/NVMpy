#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GETH_DIR="${1:-$HOME/go-ethereum}"
VMDIR="$GETH_DIR/core/vm"

G='\033[0;32m'; R='\033[0;31m'; C='\033[0;36m'; B='\033[1m'; N='\033[0m'
ok()   { echo -e "  ${G}OK${N}  $*"; }
info() { echo -e "  ${C}..${N}  $*"; }
die()  { echo -e "  ${R}ERR${N} $*"; exit 1; }

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${N}"
echo -e "${B}  VECOP precompile — Go unit tests${N}"
echo -e "${B}═══════════════════════════════════════════════════════${N}"
echo ""

[ -f "$VMDIR/evm.go" ] || die "Not a geth tree: $GETH_DIR"

# ── Copy precompile files ────────────────────────────────────────────────────
info "Copying precompile files to $VMDIR"
cp "$SCRIPT_DIR/precompile/contracts_vecop.go"      "$VMDIR/"
cp "$SCRIPT_DIR/precompile/contracts_vecop_run.go"   "$VMDIR/"
cp "$SCRIPT_DIR/precompile/contracts_vecop_test.go"  "$VMDIR/"
ok "Go files copied"

# ── Ensure precompile is registered ──────────────────────────────────────────
CONTRACTS="$VMDIR/contracts.go"
if ! grep -q 'vecOpPrecompile' "$CONTRACTS"; then
    for MAP in PrecompiledContractsOsaka PrecompiledContractsPrague PrecompiledContractsCancun; do
        AL=$(grep -n "$MAP = PrecompiledContracts{" "$CONTRACTS" | head -1 | cut -d: -f1)
        [ -n "$AL" ] && break
    done
    if [ -n "${AL:-}" ]; then
        CL=$(awk -v s="$AL" 'NR>=s{d+=gsub(/{/,"{");d-=gsub(/}/,"}")}NR>s&&d<=0{print NR;exit}' "$CONTRACTS")
        E='	common.BytesToAddress([]byte{0x20}): &vecOpPrecompile{}, // VECOP precompile'
        sed -i "${CL}i\\${E}" "$CONTRACTS"
        ok "Registered precompile in $MAP"
    fi
else
    ok "Precompile already registered"
fi

# ── Run tests ────────────────────────────────────────────────────────────────
echo ""
info "Running go test -run TestVecOp -v ./core/vm/"
echo ""

cd "$GETH_DIR"
go test -run TestVecOp -v -count=1 ./core/vm/ 2>&1 | tee /tmp/vecop_test.log

echo ""
if grep -q "^FAIL" /tmp/vecop_test.log; then
    die "Some tests FAILED"
else
    ok "All tests PASSED"
fi
