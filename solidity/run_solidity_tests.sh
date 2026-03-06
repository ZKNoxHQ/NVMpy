#!/usr/bin/env bash
# =============================================================================
# run_solidity_tests.sh — Deploy and run VecOpTest + FalconNTT on a local
#                         custom Geth dev node with the VECOP precompile/opcode.
#
# Usage:
#   ./run_solidity_tests.sh [GETH_BIN] [REPO_DIR]
#
#   GETH_BIN   path to the custom geth binary  (default: ~/go-ethereum/build/bin/geth)
#   REPO_DIR   root of the VECOP repo           (default: directory of this script)
#
# Dependencies: geth (custom build), forge + cast (Foundry), jq
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GETH_BIN="${1:-$HOME/go-ethereum/build/bin/geth}"
REPO_DIR="${2:-$SCRIPT_DIR}"

# Script lives inside solidity/ — detect whether we are already there
if [ -f "$REPO_DIR/foundry.toml" ]; then
    SOLIDITY_DIR="$REPO_DIR"
else
    SOLIDITY_DIR="$REPO_DIR/solidity"
fi
SRC_DIR="$SOLIDITY_DIR/src"

GETH_PORT=8555
GETH_DATA_DIR="$(mktemp -d /tmp/vecop-geth-XXXXXX)"
GETH_PID=""

PASS=0
FAIL=0

# ── Colour helpers ────────────────────────────────────────────────────────────
GREEN='\033[0;32m'; RED='\033[0;31m'; YELLOW='\033[1;33m'; NC='\033[0m'
ok()   { echo -e "  ${GREEN}PASS${NC}  $1"; PASS=$((PASS+1)); }
fail() { echo -e "  ${RED}FAIL${NC}  $1"; echo "        $2"; FAIL=$((FAIL+1)); }
info() { echo -e "  ${YELLOW}....${NC}  $1"; }

# ── Cleanup ───────────────────────────────────────────────────────────────────
cleanup() {
    if [ -n "$GETH_PID" ] && kill -0 "$GETH_PID" 2>/dev/null; then
        kill "$GETH_PID" 2>/dev/null || true
        for i in $(seq 1 6); do
            kill -0 "$GETH_PID" 2>/dev/null || break
            sleep 0.5
        done
    fi
    rm -rf "$GETH_DATA_DIR" 2>/dev/null || true
}
trap cleanup EXIT

# ── Sanity checks ─────────────────────────────────────────────────────────────
echo ""
echo "================================================="
echo " VECOP Solidity Test Runner"
echo "================================================="
echo ""

if [ ! -x "$GETH_BIN" ]; then
    echo "Geth binary not found or not executable: $GETH_BIN"
    echo ""
    echo "Build it first:"
    echo "  cd ~/go-ethereum && CGO_ENABLED=1 make geth"
    echo ""
    echo "Or pass the path explicitly:"
    echo "  $0 /path/to/geth"
    exit 1
fi

for tool in cast forge jq; do
    if ! command -v "$tool" &>/dev/null; then
        echo "Missing dependency: $tool"
        echo "Install Foundry: https://getfoundry.sh"
        exit 1
    fi
done

if [ ! -d "$SOLIDITY_DIR" ]; then
    echo "Solidity directory not found: $SOLIDITY_DIR"
    exit 1
fi

# Ensure the opcode variants are present in src/
for sol in FalconNTT_Opcode.sol VecOpTest_Opcode.sol; do
    if [ ! -f "$SRC_DIR/$sol" ]; then
        # Try to copy from script directory
        if [ -f "$SCRIPT_DIR/$sol" ]; then
            cp "$SCRIPT_DIR/$sol" "$SRC_DIR/$sol"
            echo "   Copied $sol to $SRC_DIR/"
        else
            echo "Warning: $SRC_DIR/$sol not found and not in script dir"
        fi
    fi
done

echo "Geth binary : $GETH_BIN  ($($GETH_BIN version 2>&1 | grep ^Version | head -1))"
echo "Repo        : $REPO_DIR"
echo "Solidity    : $SOLIDITY_DIR"
echo ""

# ── Step 1 : Start geth dev node ─────────────────────────────────────────────
echo "-- Step 1 : Start Geth dev node (port $GETH_PORT) --"

# Dev account: well-known Anvil/Hardhat key 0 (for convenience)
DEV_KEY="0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
DEV_ADDR="0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266"

"$GETH_BIN" \
    --dev \
    --dev.period=0 \
    --dev.gaslimit 500000000 \
    --rpc.gascap 0 \
    --http \
    --http.port="$GETH_PORT" \
    --http.api="eth,net,web3,debug,personal" \
    --http.corsdomain="*" \
    --datadir="$GETH_DATA_DIR" \
    --verbosity=1 \
    2>"$GETH_DATA_DIR/geth.log" &
GETH_PID=$!

# Wait for RPC to be ready
RPC="http://127.0.0.1:$GETH_PORT"
info "Waiting for RPC..."
for i in $(seq 1 30); do
    if cast block-number --rpc-url "$RPC" &>/dev/null 2>&1; then
        break
    fi
    sleep 0.5
    if [ "$i" -eq 30 ]; then
        echo "Geth RPC did not come up. Log:"
        tail -20 "$GETH_DATA_DIR/geth.log"
        exit 1
    fi
done

# Get the dev account from geth (--dev creates one automatically)
DEV_ADDR_GETH=$(cast rpc --rpc-url "$RPC" eth_accounts | jq -r '.[0]')
echo "   RPC ready  OK"
echo "   Dev account: $DEV_ADDR_GETH"

# ── Step 2 : Build Solidity contracts ─────────────────────────────────────────
echo ""
echo "-- Step 2 : Compile contracts --"

(cd "$SOLIDITY_DIR" && forge build --via-ir --silent 2>&1) || {
    echo "forge build failed:"
    (cd "$SOLIDITY_DIR" && forge build --via-ir 2>&1) | head -30
    exit 1
}
echo "   forge build  OK"

# ── Step 3 : Deploy contracts ─────────────────────────────────────────────────
echo ""
echo "-- Step 3 : Deploy contracts --"

# deploy NAME — prints address to stdout, progress to stderr
deploy() {
    local name="$1"
    local bytecode deploy_out addr

    echo "   [$name] getting bytecode..." >&2
    bytecode=$(cd "$SOLIDITY_DIR" && forge inspect --via-ir "${name}" bytecode 2>&1 | tr -d '[:space:]')
    if [ -z "$bytecode" ]; then echo "   [$name] ERROR: empty bytecode" >&2; exit 1; fi
    echo "   [$name] bytecode: ${#bytecode} hex chars" >&2


    echo "   [$name] sending deployment tx..." >&2
    local deploy_out
    for attempt in $(seq 1 5); do
        deploy_out=$(cast send \
            --rpc-url "$RPC" \
            --from "$DEV_ADDR_GETH" \
            --unlocked \
            --create "$bytecode" \
            --json 2>&1) && break
        sleep 2
    done

    addr=$(echo "$deploy_out" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
    print(d.get('contractAddress') or d.get('creates') or '')
except: print('')
" 2>/dev/null | tr -d '[:space:]')

    if [ -z "$addr" ] || [ "$addr" = "null" ]; then
        echo "   [$name] ERROR: deploy failed" >&2
        echo "$deploy_out" | head -5 >&2
        exit 1
    fi

    echo "   $name  ->  $addr" >&2
    echo "$addr"
}

VECOP_TEST_ADDR=$(deploy VecOpTest_Opcode)
FALCON_NTT_ADDR=$(deploy FalconNTT_Tests)

# ── Wait for geth indexing to finish before running tests ─────────────────────
echo ""
echo "   Waiting for geth to finish indexing..."
for i in $(seq 1 60); do
    result=$(timeout 5 cast call --rpc-url "$RPC" --from "$DEV_ADDR_GETH"         "$VECOP_TEST_ADDR" "stub()(address)" 2>&1) && break
    echo "   ... ($i/60)"
    sleep 2
done
echo "   Geth ready for calls  OK"

# ── Step 4 : Run VecOpTest ────────────────────────────────────────────────────
echo ""
echo "-- Step 4 : VecOpTest --"

run_test() {
    local contract="$1"
    local fn="$2"
    local label="$3"
    local result
    result=$(timeout 30 cast call --rpc-url "$RPC" --from "$DEV_ADDR_GETH"         "$contract" "${fn}()" 2>&1) || true
    if echo "$result" | grep -qi "revert\|error\|Error"; then
        local reason
        reason=$(echo "$result" | head -1 | sed 's/^[[:space:]]*//' 2>/dev/null || true)
        fail "$label" "$reason"
    else
        ok "$label"
    fi
}

run_test "$VECOP_TEST_ADDR" "testBasicAdd"   "VecOpTest::testBasicAdd"
run_test "$VECOP_TEST_ADDR" "testMulMod"     "VecOpTest::testMulMod"
run_test "$VECOP_TEST_ADDR" "testSubMod"     "VecOpTest::testSubMod"
run_test "$VECOP_TEST_ADDR" "testDot"        "VecOpTest::testDot"
run_test "$VECOP_TEST_ADDR" "testSubNoMod"   "VecOpTest::testSubNoMod"

RUNALL=$(timeout 30 cast call --rpc-url "$RPC" --from "$DEV_ADDR_GETH" "$VECOP_TEST_ADDR" "runAll()(string)" 2>&1) || true
if echo "$RUNALL" | grep -qi "revert\|error"; then
    fail "VecOpTest::runAll" "$RUNALL"
else
    ok "VecOpTest::runAll ($RUNALL)"
fi

# ── Step 5 : Run FalconNTT ────────────────────────────────────────────────────
echo ""
echo "-- Step 5 : FalconNTT --"

run_test "$FALCON_NTT_ADDR" "testRoundtrip"       "FalconNTT::testRoundtrip"
run_test "$FALCON_NTT_ADDR" "testLinearity"       "FalconNTT::testLinearity"
run_test "$FALCON_NTT_ADDR" "testRange"           "FalconNTT::testRange"
run_test "$FALCON_NTT_ADDR" "testZero"            "FalconNTT::testZero"
run_test "$FALCON_NTT_ADDR" "testPolyMulIdentity" "FalconNTT::testPolyMulIdentity"
run_test "$FALCON_NTT_ADDR" "testConvolution"     "FalconNTT::testConvolution"

FALCON_ALL=$(timeout 60 cast call --rpc-url "$RPC" --from "$DEV_ADDR_GETH" "$FALCON_NTT_ADDR" "runAllTests()(string)" 2>&1) || true
if echo "$FALCON_ALL" | grep -qi "revert\|error"; then
    fail "FalconNTT::runAllTests" "$FALCON_ALL"
else
    ok "FalconNTT::runAllTests ($FALCON_ALL)"
fi

# ── Step 6 : Gas benchmarks ───────────────────────────────────────────────────
echo ""
echo "-- Step 6 : Gas benchmarks --"

bench() {
    local label="$1" contract="$2" fn="$3"
    local raw gas
    raw=$(timeout 60 cast call --rpc-url "$RPC" --from "$DEV_ADDR_GETH" "$contract" "${fn}()(uint256)" 2>&1 || true)
    # cast returns decimal or hex (0x...); normalise to decimal
    gas=$(python3 -c "import sys; v='${raw}'.split()[0].strip(); print(int(v,16) if v.startswith('0x') else int(v))" 2>/dev/null || echo "")
    if [ -n "$gas" ]; then
        printf "  %-45s %s gas\n" "$label" "$gas"
    else
        printf "  %-45s FAILED: %s\n" "$label" "$raw"
    fi
}

bench "FalconNTT::gasNttForward" "$FALCON_NTT_ADDR" "gasNttForward"
bench "FalconNTT::gasNttInverse" "$FALCON_NTT_ADDR" "gasNttInverse"

for N in 64 256 512; do
    RAW=$(timeout 60 cast call --rpc-url "$RPC" --from "$DEV_ADDR_GETH" "$VECOP_TEST_ADDR"         "benchSingle(uint256,uint256,uint256)(uint256)" 2 998244353 "$N" 2>&1 || echo "FAILED")
    GAS=$(python3 -c "v='${RAW}'.split()[0].strip(); print(int(v,16) if v.startswith('0x') else int(v))" 2>/dev/null || echo "")
    if [ -n "$GAS" ]; then
        printf "  %-45s %s gas\n" "VecOpTest::benchSingle(MUL,998244353,$N)" "$GAS"
    else
        printf "  %-45s Error: %s\n" "VecOpTest::benchSingle(MUL,998244353,$N)" "$RAW"
        FAIL=$((FAIL+1))
    fi
done

# ── Summary ───────────────────────────────────────────────────────────────────
echo ""
echo "================================================="
echo " Results: $PASS passed, $FAIL failed"
echo "================================================="

if [ "$FAIL" -gt 0 ]; then
    echo ""
    echo "Some tests FAILED."
    echo "Geth log: $GETH_DATA_DIR/geth.log (removed on exit)"
    exit 1
else
    echo ""
    echo "All tests PASSED."
fi
