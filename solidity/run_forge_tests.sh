#!/usr/bin/env bash
set -euo pipefail

# ======================================================================
#  run_forge_tests.sh — Test VECOP precompile via Forge + local geth
#
#  Usage:
#    ./run_forge_tests.sh [GETH_DIR]
#
#  GETH_DIR defaults to ~/go-ethereum (your patched fork).
#  The script:
#    1. Builds geth from the fork
#    2. Starts geth --dev (port 8545)
#    3. Installs forge-std if missing
#    4. Runs forge test --fork-url http://127.0.0.1:8545
#    5. Stops geth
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
fail()  { echo -e "${RED}[FAIL]${NC}  $*"; }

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

# ==== Step 1: Build geth ====
echo ""
echo "========================================"
echo "  Step 1: Build geth from fork"
echo "========================================"

if [ ! -d "$GETH_DIR" ]; then
    fail "Geth directory not found: $GETH_DIR"
    exit 1
fi

info "Building geth (pure Go)..."
cd "$GETH_DIR"
go build -o ./build/bin/geth ./cmd/geth 2>&1
ok "geth built: $GETH_DIR/build/bin/geth"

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
    --http.addr 0.0.0.0 \
    --http.port "$RPC_PORT" \
    --http.api eth,net,web3 \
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
        fail "geth did not start in 30s"
        cat "$TMPDIR_GETH/geth.log"
        exit 1
    fi
    sleep 1
done

# ==== Step 3: Install forge-std ====
echo ""
echo "========================================"
echo "  Step 3: Forge dependencies"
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

# ==== Step 4: Compile & test ====
echo ""
echo "========================================"
echo "  Step 4: Compile & run tests"
echo "========================================"

forge build
ok "Compilation succeeded"

info "Running tests against local geth (fork mode)..."
forge test --fork-url "$RPC_URL" -vvv
ok "All tests passed"

# ==== Done ====
echo ""
echo "========================================"
echo "  Done — all VECOP precompile tests OK"
echo "========================================"
