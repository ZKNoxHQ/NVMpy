#!/usr/bin/env bash
set -euo pipefail

# ======================================================================
#  run_forge_tests.sh — Deploy & test VECOP precompile on local geth
#
#  Usage:
#    ./run_forge_tests.sh [GETH_DIR]
#
#  GETH_DIR defaults to ~/go-ethereum (your patched fork).
#  The script:
#    1. Builds geth from the fork
#    2. Starts geth --dev (port 8545)
#    3. Installs forge-std if missing, compiles
#    4. Deploys VecOpTest on geth dev
#    5. Calls each test function via cast call (executed by geth's EVM)
#    6. Stops geth
# ======================================================================

GETH_DIR="${1:-$HOME/go-ethereum}"
RPC_PORT=8545
RPC_URL="http://127.0.0.1:${RPC_PORT}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

RED='\033[0;31m'
GREEN='\033[0;32m'
CYAN='\033[0;36m'
NC='\033[0m'

info()  { echo -e "${CYAN}[INFO]${NC}  $*"; }
ok()    { echo -e "${GREEN}[ OK ]${NC}  $*"; }
fail()  { echo -e "${RED}[FAIL]${NC}  $*"; exit 1; }

PASSED=0
FAILED=0

run_test() {
    local name="$1"
    local sig="$2"
    local result
    if result=$(cast call "$CONTRACT" "$sig" --rpc-url "$RPC_URL" 2>&1); then
        ok "$name"
        PASSED=$((PASSED + 1))
    else
        echo -e "${RED}[FAIL]${NC}  $name"
        echo "        $result"
        FAILED=$((FAILED + 1))
    fi
}

cleanup() {
    if [ -n "${GETH_PID:-}" ]; then
        info "Stopping geth (pid $GETH_PID)..."
        kill "$GETH_PID" 2>/dev/null || true
        wait "$GETH_PID" 2>/dev/null || true
    fi
    if [ -n "${TMPDIR_GETH:-}" ]; then
        rm -rf "$TMPDIR_GETH"
    fi
}
trap cleanup EXIT

# ==== Step 1: Check & build geth ====
echo ""
echo "========================================"
echo "  Step 1: Build geth from fork"
echo "========================================"

if [ ! -d "$GETH_DIR" ]; then
    fail "Geth directory not found: $GETH_DIR"
fi

VMDIR="$GETH_DIR/core/vm"
if [ ! -f "$VMDIR/contracts_vecop.go" ]; then
    fail "VECOP precompile not found in $VMDIR

  You need to fork geth first with the VECOP precompile.
  Run:  ./run_all.sh $GETH_DIR
  from your gethfork/ directory, then re-run this script."
fi

info "Building geth (pure Go)..."
cd "$GETH_DIR"
go build -o ./build/bin/geth ./cmd/geth 2>&1
ok "geth built"

GETH_BIN="$GETH_DIR/build/bin/geth"

# ==== Step 2: Start geth --dev ====
echo ""
echo "========================================"
echo "  Step 2: Start geth --dev"
echo "========================================"

TMPDIR_GETH=$(mktemp -d)
info "Datadir: $TMPDIR_GETH"

"$GETH_BIN" \
    --dev \
    --datadir "$TMPDIR_GETH" \
    --http \
    --http.addr 127.0.0.1 \
    --http.port "$RPC_PORT" \
    --http.api eth,net,web3,personal \
    --verbosity 1 \
    &>"$TMPDIR_GETH/geth.log" &
GETH_PID=$!

info "Waiting for geth RPC (pid $GETH_PID)..."
for i in $(seq 1 30); do
    if curl -s -X POST "$RPC_URL" \
         -H "Content-Type: application/json" \
         -d '{"jsonrpc":"2.0","method":"eth_blockNumber","params":[],"id":1}' \
         &>/dev/null; then
        ok "geth RPC ready on $RPC_URL"
        break
    fi
    if [ "$i" -eq 30 ]; then
        fail "geth did not start in 30s. Log: $TMPDIR_GETH/geth.log"
    fi
    sleep 1
done

# Wait for transaction indexing to complete
info "Waiting for tx indexing..."
for i in $(seq 1 30); do
    if cast block-number --rpc-url "$RPC_URL" &>/dev/null; then
        # Try a dummy eth_getBalance to confirm indexer is ready
        if cast balance 0x0000000000000000000000000000000000000000 --rpc-url "$RPC_URL" &>/dev/null; then
            ok "Indexing complete"
            break
        fi
    fi
    if [ "$i" -eq 30 ]; then
        fail "Transaction indexing did not complete in 30s"
    fi
    sleep 1
done

# Get dev account (pre-funded, already unlocked)
DEV_ACCOUNT=$(curl -s -X POST "$RPC_URL" \
    -H "Content-Type: application/json" \
    -d '{"jsonrpc":"2.0","method":"eth_accounts","params":[],"id":1}' \
    | grep -oP '"0x[0-9a-fA-F]{40}"' | head -1 | tr -d '"')

if [ -z "$DEV_ACCOUNT" ]; then
    fail "No dev account found"
fi
info "Dev account: $DEV_ACCOUNT"

# ==== Step 3: Compile ====
echo ""
echo "========================================"
echo "  Step 3: Compile"
echo "========================================"

cd "$SCRIPT_DIR"

if [ ! -d "lib/forge-std" ]; then
    info "Installing forge-std..."
    if [ ! -d ".git" ]; then
        git init -q
    fi
    forge install foundry-rs/forge-std --no-commit 2>/dev/null || {
        info "forge install failed, cloning directly..."
        mkdir -p lib
        git clone --depth 1 https://github.com/foundry-rs/forge-std.git lib/forge-std 2>/dev/null
    }
    ok "forge-std installed"
else
    ok "forge-std already present"
fi

forge build --force 2>&1 | tail -3
ok "Compilation succeeded"

# ==== Step 4: Deploy ====
echo ""
echo "========================================"
echo "  Step 4: Deploy VecOpTest"
echo "========================================"

# Get bytecode from forge build output
BYTECODE=$(jq -r '.bytecode.object' out/VecOpTest.sol/VecOpTest.json)
if [ -z "$BYTECODE" ] || [ "$BYTECODE" = "null" ]; then
    fail "Could not read bytecode from out/VecOpTest.sol/VecOpTest.json"
fi

info "Deploying VecOpTest via cast send..."
for attempt in $(seq 1 5); do
    DEPLOY_OUTPUT=$(cast send \
        --rpc-url "$RPC_URL" \
        --from "$DEV_ACCOUNT" \
        --unlocked \
        --create "$BYTECODE" \
        --json \
        2>&1) && break
    info "Deploy attempt $attempt failed, retrying in 2s..."
    sleep 2
done

echo "$DEPLOY_OUTPUT" | jq . 2>/dev/null || echo "$DEPLOY_OUTPUT"

CONTRACT=$(echo "$DEPLOY_OUTPUT" | jq -r '.contractAddress // empty' 2>/dev/null || true)
if [ -z "$CONTRACT" ]; then
    fail "Deploy failed (see output above)"
fi
ok "VecOpTest deployed at $CONTRACT"

# ==== Step 5: Run tests ====
echo ""
echo "========================================"
echo "  Step 5: Run tests (cast call)"
echo "========================================"

run_test "testBasicAdd"  "testBasicAdd()(bool)"
run_test "testMulMod"    "testMulMod()(bool)"
run_test "testSubMod"    "testSubMod()(bool)"
run_test "testDot"       "testDot()(bool)"
run_test "testSubNoMod"  "testSubNoMod()(bool)"
run_test "testLargeN"    "testLargeN()(bool)"
run_test "runAll"        "runAll()(string)"

# ==== Step 6: Gas measurement ====
echo ""
echo "========================================"
echo "  Step 6: Gas measurement (N=512)"
echo "========================================"

# Use cast call --trace to get gas, or estimate gas
for op_name in "ADD_nomod:+" "MUL_mod:*" "SUB_mod:-"; do
    IFS=':' read -r label opchar <<< "$op_name"

    # Build calldata for a direct call to 0x20 with N=512
    # Simpler: use cast estimate on the test functions
    GAS=$(cast estimate "$CONTRACT" "testBasicAdd()" --rpc-url "$RPC_URL" --from "$DEV_ACCOUNT" 2>/dev/null || echo "?")
done

# Estimate gas for each test to show relative costs
echo ""
info "Gas estimates (total tx gas including EVM overhead):"
for test_fn in "testBasicAdd" "testMulMod" "testSubMod" "testDot" "testSubNoMod" "testLargeN"; do
    GAS=$(cast estimate "$CONTRACT" "${test_fn}()" \
        --rpc-url "$RPC_URL" \
        --from "$DEV_ACCOUNT" 2>/dev/null || echo "error")
    printf "  %-20s %s gas\n" "$test_fn" "$GAS"
done

# Direct precompile call: ADD nomod N=4
# Header: op='+' (0x2B), mod=0, inBit=2, outBit=2, outSide=0
# Lanes: [1,2,3,4,10,20,30,40]
echo ""
info "Direct precompile gas (cast estimate to 0x20):"
ADD4_CALLDATA="000000000000000000000000000000000000000000000000000000000000002b0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000200000000000000000000000000000000000000000000000000000000000000020000000000000000000000000000000000000000000000000000000000000000000000010000000200000003000000040000000a000000140000001e00000028"
GAS_DIRECT=$(cast estimate --to 0x0000000000000000000000000000000000000020 \
    --data "0x${ADD4_CALLDATA}" \
    --rpc-url "$RPC_URL" \
    --from "$DEV_ACCOUNT" 2>/dev/null || echo "error")
printf "  %-20s %s gas  (formula: 8+4=12)\n" "ADD nomod N=4" "$GAS_DIRECT"

# ==== Summary ====
echo ""
echo "========================================"
echo "  Results: $PASSED passed, $FAILED failed"
echo "========================================"

if [ "$FAILED" -gt 0 ]; then
    echo ""
    fail "$FAILED test(s) failed"
fi

echo ""
ok "All VECOP precompile tests passed on geth"
