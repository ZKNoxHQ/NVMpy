#!/usr/bin/env bash
# =============================================================================
# rebuild_and_test.sh — Intègre VECOP dans geth, recompile, teste
#
# Usage:  ./rebuild_and_test.sh [GETH_DIR]
#   GETH_DIR  default: ~/go-ethereum
#
# À lancer depuis la racine de NVMpy/
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GETH_DIR="${1:-$HOME/go-ethereum}"
OPCODE_DIR="$SCRIPT_DIR/opcode"
SOLIDITY_DIR="$SCRIPT_DIR/solidity"

RED='\033[0;31m'; GREEN='\033[0;32m'; CYAN='\033[0;36m'; NC='\033[0m'
ok()   { echo -e "${GREEN}  OK${NC}  $*"; }
info() { echo -e "${CYAN}  ..${NC}  $*"; }
die()  { echo -e "${RED} ERR${NC}  $*"; exit 1; }

echo ""
echo "================================================="
echo " VECOP — Rebuild & Test"
echo "================================================="
echo " Geth dir  : $GETH_DIR"
echo " Opcode dir: $OPCODE_DIR"
echo ""

# ── Step 1: Intégration ───────────────────────────────────────────────────────
echo "-- Step 1: integrate_vecop.sh --"
[ -f "$OPCODE_DIR/integrate_vecop.sh" ] || die "integrate_vecop.sh not found in $OPCODE_DIR"
[ -f "$OPCODE_DIR/precompile_fast.c" ] || die "precompile_fast.c not found in $OPCODE_DIR"

bash "$OPCODE_DIR/integrate_vecop.sh" "$GETH_DIR"
echo ""

# ── Step 2: Vérification des fichiers ─────────────────────────────────────────
echo "-- Step 2: Verify patched sources --"

for f in \
    "$GETH_DIR/core/vm/instructions_vecop.go" \
    "$GETH_DIR/core/vm/vecop_avx2.c" \
    "$GETH_DIR/core/vm/vecop_avx2.h"; do
    [ -f "$f" ] && ok "$f" || die "Missing: $f"
done

VECOP_IN_OPCODES=$(grep -c "VECOP" "$GETH_DIR/core/vm/opcodes.go" 2>/dev/null || echo 0)
VECOP_IN_JUMP=$(grep -c "VECOP" "$GETH_DIR/core/vm/jump_table.go" 2>/dev/null || echo 0)
ok "opcodes.go     : $VECOP_IN_OPCODES reference(s)"
ok "jump_table.go  : $VECOP_IN_JUMP reference(s)"

[ "$VECOP_IN_JUMP" -ge 1 ] || die "jump_table.go has 0 VECOP references — integration incomplete"
echo ""

# ── Step 3: Compilation CGO ───────────────────────────────────────────────────
echo "-- Step 3: Build geth (CGO_ENABLED=1) --"
info "This may take 1-3 minutes..."
cd "$GETH_DIR"
CGO_ENABLED=1 make geth 2>&1 | tail -5
GETH_BIN="$GETH_DIR/build/bin/geth"
[ -x "$GETH_BIN" ] || die "geth binary not found after build"
ok "geth built: $GETH_BIN"
VERSION=$("$GETH_BIN" version 2>&1 | grep "^Version" | head -1)
ok "version: $VERSION"
echo ""

# ── Step 4: Smoke test — opcode 0x4c ─────────────────────────────────────────
echo "-- Step 4: Smoke test opcode 0x4c --"
info "Starting temporary geth dev node..."

TMPDIR_SMOKE=$(mktemp -d)
"$GETH_BIN" --dev --dev.gaslimit 500000000 --rpc.gascap 0 \
    --http --http.port 8556 --http.api eth,net,web3,personal \
    --datadir "$TMPDIR_SMOKE" --verbosity 1 \
    </dev/null &>"$TMPDIR_SMOKE/geth.log" &
SMOKE_PID=$!
trap "kill $SMOKE_PID 2>/dev/null; rm -rf $TMPDIR_SMOKE" EXIT

SMOKE_RPC="http://127.0.0.1:8556"
for i in $(seq 1 30); do
    curl -s -X POST "$SMOKE_RPC" -H "Content-Type: application/json" \
        -d '{"jsonrpc":"2.0","method":"eth_blockNumber","params":[],"id":1}' \
        &>/dev/null && break
    sleep 1
done

# Wait for tx indexing
ACCOUNT=$(curl -s -X POST "$SMOKE_RPC" -H "Content-Type: application/json" \
    -d '{"jsonrpc":"2.0","method":"eth_accounts","params":[],"id":1}' \
    | python3 -c "import sys,json; a=json.load(sys.stdin)['result']; print(a[0])")

for i in $(seq 1 30); do
    cast send --rpc-url "$SMOKE_RPC" --from "$ACCOUNT" --unlocked \
        --value 0 "$ACCOUNT" &>/dev/null && break
    sleep 2
done

# Deploy stub
STUB="6021600c60003960216000f360e03560c03560a0356080356060356040356020356000354c60005260206000f3"
DEPLOY=$(cast send --rpc-url "$SMOKE_RPC" --from "$ACCOUNT" --unlocked \
    --create "0x$STUB" --json 2>&1)
STUB_ADDR=$(echo "$DEPLOY" | python3 -c "
import sys,json
d=json.load(sys.stdin)
print(d.get('contractAddress') or d.get('creates') or '')
" 2>/dev/null)
[ -z "$STUB_ADDR" ] && die "Stub deploy failed: $DEPLOY"

# Call stub with trivial ADD (no data — just check opcode doesn't revert)
CALLDATA=$(python3 -c "
args = [0, 0x10, 0, 2, 2, 0, 0, 0]
print('0x' + ''.join(f'{a:064x}' for a in args))
")
RESP=$(curl -s -X POST "$SMOKE_RPC" -H "Content-Type: application/json" \
    -d "{\"jsonrpc\":\"2.0\",\"method\":\"eth_call\",\"params\":[{\"from\":\"$ACCOUNT\",\"to\":\"$STUB_ADDR\",\"data\":\"$CALLDATA\"},\"latest\"],\"id\":1}")

if echo "$RESP" | grep -q "error"; then
    MSG=$(echo "$RESP" | python3 -c "import sys,json; print(json.load(sys.stdin)['error']['message'])" 2>/dev/null)
    die "Opcode 0x4c not recognized: $MSG"
fi
ok "Opcode 0x4c recognized and executes without revert"

kill $SMOKE_PID 2>/dev/null; rm -rf "$TMPDIR_SMOKE"
trap - EXIT
echo ""

# ── Step 5: Full Solidity test suite ─────────────────────────────────────────
echo "-- Step 5: Full Solidity test suite --"
[ -f "$SOLIDITY_DIR/run_solidity_tests.sh" ] || die "run_solidity_tests.sh not found"
bash "$SOLIDITY_DIR/run_solidity_tests.sh" "$GETH_BIN" "$SOLIDITY_DIR"
