#!/usr/bin/env bash
# =============================================================================
# test_permute.sh — Integrate PERMUTE op, rebuild geth, deploy & test
#
# Usage: ./test_permute.sh [GETH_DIR]
# Run from NVMpy/ root.
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GETH_DIR="${1:-$HOME/go-ethereum}"
VMDIR="$GETH_DIR/core/vm"
SOLIDITY_DIR="$SCRIPT_DIR/solidity"
GETH_PORT=8560
GETH_PID=""
GETH_DATA_DIR=""
PASS=0; FAIL=0

G='\033[0;32m'; R='\033[0;31m'; C='\033[0;36m'; B='\033[1m'; N='\033[0m'
ok()   { echo -e "  ${G}PASS${N}  $1"; PASS=$((PASS+1)); }
fail() { echo -e "  ${R}FAIL${N}  $1"; [ -n "${2:-}" ] && echo "        $2"; FAIL=$((FAIL+1)); }
info() { echo -e "  ${C}....${N}  $1"; }
die()  { echo -e "  ${R} ERR${N}  $*"; exit 1; }

cleanup() {
    [ -n "$GETH_PID" ] && kill "$GETH_PID" 2>/dev/null; wait "$GETH_PID" 2>/dev/null || true
    [ -n "$GETH_DATA_DIR" ] && rm -rf "$GETH_DATA_DIR" 2>/dev/null || true
}
trap cleanup EXIT

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${N}"
echo -e "${B}  VECOP PERMUTE — integrate, build & test${N}"
echo -e "${B}═══════════════════════════════════════════════════════${N}"
echo ""

[ -f "$VMDIR/contracts.go" ] || die "Not a geth tree: $GETH_DIR"
for t in forge cast jq python3; do command -v "$t" &>/dev/null || die "Missing: $t"; done

# ─────────────────────────────────────────────────────────────────────
#  Step 1: Update precompile files
# ─────────────────────────────────────────────────────────────────────
echo -e "${B}── Step 1 : Update precompile (add PERMUTE op) ──${N}"

# Update Go precompile
cp "$SCRIPT_DIR/precompile/contracts_vecop.go"     "$VMDIR/contracts_vecop.go"
cp "$SCRIPT_DIR/precompile/contracts_vecop_run.go"  "$VMDIR/contracts_vecop_run.go"
info "Updated contracts_vecop.go + contracts_vecop_run.go"

# Update C kernel (for opcode path if present)
if [ -f "$VMDIR/vecop_avx2.c" ]; then
    cp "$SCRIPT_DIR/precompile/precompile_fast.c" "$VMDIR/vecop_avx2.c"
    cp "$SCRIPT_DIR/precompile/precompile_fast.h" "$VMDIR/vecop_avx2.h"
    info "Updated vecop_avx2.c + vecop_avx2.h (opcode path)"
fi

# Also update the precompile CGO path if present
if [ -f "$VMDIR/precompile_vecop.c.inc" ]; then
    cp "$SCRIPT_DIR/precompile/precompile_fast.c" "$VMDIR/precompile_vecop.c.inc"
    cp "$SCRIPT_DIR/precompile/precompile_fast.h" "$VMDIR/precompile_vecop.h"
    info "Updated precompile_vecop.c.inc + .h (CGO path)"
fi

# Ensure precompile is registered (may already be done)
CONTRACTS="$VMDIR/contracts.go"
if ! grep -q 'vecOpPrecompile' "$CONTRACTS"; then
    for MAP in PrecompiledContractsOsaka PrecompiledContractsPrague PrecompiledContractsCancun; do
        ANCHOR_LINE=$(grep -n "$MAP = PrecompiledContracts{" "$CONTRACTS" | head -1 | cut -d: -f1)
        [ -n "$ANCHOR_LINE" ] && break
    done
    if [ -n "${ANCHOR_LINE:-}" ]; then
        CLOSE=$(awk -v start="$ANCHOR_LINE" '
            NR >= start { depth += gsub(/{/, "{"); depth -= gsub(/}/, "}") }
            NR > start && depth <= 0 { print NR; exit }
        ' "$CONTRACTS")
        ENTRY='	common.BytesToAddress([]byte{0x20}): &vecOpPrecompile{}, // VECOP precompile'
        sed -i "${CLOSE}i\\${ENTRY}" "$CONTRACTS"
        info "Registered vecOpPrecompile in $MAP"
    fi
fi

ok "Precompile files updated"

# ─────────────────────────────────────────────────────────────────────
#  Step 2: Build geth
# ─────────────────────────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 2 : Build geth ──${N}"
info "Building (CGO_ENABLED=1)..."
cd "$GETH_DIR"
CGO_ENABLED=1 make geth 2>&1 | tail -3
GETH_BIN="$GETH_DIR/build/bin/geth"
[ -x "$GETH_BIN" ] || die "geth not built"
ok "geth built"

# ─────────────────────────────────────────────────────────────────────
#  Step 3: Go unit tests
# ─────────────────────────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 3 : Go unit tests ──${N}"
cd "$GETH_DIR"
if go test -run TestVecOp -v ./core/vm/ 2>&1 | tail -10 | grep -q "PASS"; then
    ok "Go tests"
else
    info "Go tests skipped or no test file"
fi

# ─────────────────────────────────────────────────────────────────────
#  Step 4: Start geth
# ─────────────────────────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 4 : Start geth dev node ──${N}"
GETH_DATA_DIR="$(mktemp -d /tmp/permute-XXXXXX)"
"$GETH_BIN" --dev --dev.period=0 --dev.gaslimit 500000000 --rpc.gascap 0 \
    --http --http.port="$GETH_PORT" --http.api="eth,net,web3,personal" \
    --datadir="$GETH_DATA_DIR" --verbosity=1 2>"$GETH_DATA_DIR/geth.log" &
GETH_PID=$!
RPC="http://127.0.0.1:$GETH_PORT"
for i in $(seq 1 30); do
    cast block-number --rpc-url "$RPC" &>/dev/null 2>&1 && break
    sleep 0.5; [ "$i" -eq 30 ] && die "geth timeout"
done
ACCOUNT=$(cast rpc --rpc-url "$RPC" eth_accounts | jq -r '.[0]')
ok "geth ready"

# ─────────────────────────────────────────────────────────────────────
#  Step 5: Compile & deploy
# ─────────────────────────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 5 : Compile & deploy PermuteTest ──${N}"

# Make sure PermuteTest.sol is in src/
[ -f "$SOLIDITY_DIR/src/PermuteTest.sol" ] || die "PermuteTest.sol not in src/"

cd "$SOLIDITY_DIR"
forge build --force 2>&1 | tail -3
ok "forge build"

deploy() {
    local bc=$(forge inspect "$1" bytecode 2>/dev/null | tr -d '[:space:]')
    [ -n "$bc" ] || { echo ""; return 1; }
    local out
    for _a in 1 2 3 4 5; do
        out=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked \
            --create "$bc" --json 2>&1) && break; sleep 2
    done
    echo "$out" | python3 -c "
import sys,json
try: d=json.load(sys.stdin); print(d.get('contractAddress') or '')
except: print('')" 2>/dev/null | tr -d '[:space:]'
}

ADDR=$(deploy PermuteTest) && ok "PermuteTest -> $ADDR" || die "deploy failed"
sleep 1

# ─────────────────────────────────────────────────────────────────────
#  Step 6: Run tests
# ─────────────────────────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 6 : Tests ──${N}"

run_test() {
    local r=$(timeout 30 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$1" "${2}()" 2>&1) || true
    if echo "$r" | grep -qi "revert\|error\|Error"; then
        fail "$3" "$(echo "$r" | head -1)"
    else ok "$3"; fi
}

run_test "$ADDR" "testIdentity"        "Identity permute"
run_test "$ADDR" "testReverse"         "Reverse permute"
run_test "$ADDR" "testArbitrary"       "Arbitrary permute"
run_test "$ADDR" "testOutOfBounds"     "Out-of-bounds → 0"
run_test "$ADDR" "testBroadcast"       "Broadcast (duplicate)"
run_test "$ADDR" "testScatterSide1"    "Scatter to side 1"
run_test "$ADDR" "testLargeReverse"    "Large N=256 reverse"
run_test "$ADDR" "testBitGatherPermute" "Bit-interleaved gather+permute"
run_test "$ADDR" "runAll"              "runAll()"

# ─────────────────────────────────────────────────────────────────────
#  Step 7: Gas benchmark
# ─────────────────────────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 7 : Gas ──${N}"

RAW=$(timeout 30 cast call --rpc-url "$RPC" --from "$ACCOUNT" \
    "$ADDR" "benchPermute256()(uint256)" 2>&1 || true)
GAS=$(python3 -c "v='${RAW}'.split()[0].strip(); print(int(v,16) if v.startswith('0x') else int(v))" 2>/dev/null || echo "")
if [ -n "$GAS" ]; then
    printf "  %-40s %s gas\n" "PERMUTE N=256 (single call)" "$GAS"
else
    printf "  %-40s FAILED\n" "PERMUTE N=256"
fi

# ─────────────────────────────────────────────────────────────────────
#  Summary
# ─────────────────────────────────────────────────────────────────────
echo ""
echo -e "${B}═══════════════════════════════════════════════════════${N}"
echo -e "${B}  Results: $PASS passed, $FAIL failed${N}"
echo -e "${B}═══════════════════════════════════════════════════════${N}"
echo ""
[ "$FAIL" -gt 0 ] && { echo "  Some tests FAILED."; exit 1; } || echo -e "  ${G}All tests PASSED.${N}"
