#!/usr/bin/env bash
# bench_chain8.sh — Compile, deploy & benchmark Chain8 (precompile vs opcode)
# Usage: ./bench_chain8.sh [GETH_BIN]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GETH_BIN="${1:-$HOME/go-ethereum/build/bin/geth}"
SOLIDITY_DIR="$SCRIPT_DIR/solidity"
GETH_PORT=8558
GETH_PID=""
GETH_DATA_DIR=""

GREEN='\033[0;32m'; RED='\033[0;31m'; CYAN='\033[0;36m'
BOLD='\033[1m'; NC='\033[0m'
info() { echo -e "  ${CYAN}..${NC}  $*"; }
ok()   { echo -e "  ${GREEN}OK${NC}  $*"; }
die()  { echo -e "  ${RED}ERR${NC} $*"; exit 1; }

cleanup() {
    [ -n "$GETH_PID" ] && kill "$GETH_PID" 2>/dev/null; wait "$GETH_PID" 2>/dev/null || true
    [ -n "$GETH_DATA_DIR" ] && rm -rf "$GETH_DATA_DIR" 2>/dev/null || true
}
trap cleanup EXIT

[ -x "$GETH_BIN" ]          || die "geth not found: $GETH_BIN"
command -v forge &>/dev/null || die "forge not found"
command -v cast  &>/dev/null || die "cast not found"

info "Compiling..."
(cd "$SOLIDITY_DIR" && forge build --force 2>&1 | tail -3)
ok "forge build"

GETH_DATA_DIR="$(mktemp -d /tmp/chain8-XXXXXX)"
"$GETH_BIN" --dev --dev.period=0 --dev.gaslimit 500000000 --rpc.gascap 0 \
    --http --http.port="$GETH_PORT" --http.api="eth,net,web3,personal" \
    --datadir="$GETH_DATA_DIR" --verbosity=1 \
    2>"$GETH_DATA_DIR/geth.log" &
GETH_PID=$!

RPC="http://127.0.0.1:$GETH_PORT"
for i in $(seq 1 30); do
    cast block-number --rpc-url "$RPC" &>/dev/null 2>&1 && break
    sleep 0.5; [ "$i" -eq 30 ] && die "geth did not start"
done
ACCOUNT=$(cast rpc --rpc-url "$RPC" eth_accounts | jq -r '.[0]')
ok "geth ready (dev=$ACCOUNT)"

deploy() {
    local name="$1"
    local bc=$(cd "$SOLIDITY_DIR" && forge inspect "${name}" bytecode 2>/dev/null | tr -d '[:space:]')
    [ -n "$bc" ] || { echo ""; return; }
    local out
    for i in 1 2 3; do
        out=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked \
            --create "$bc" --json 2>&1) && break; sleep 2
    done
    echo "$out" | python3 -c "
import sys,json
try: d=json.load(sys.stdin); print(d.get('contractAddress') or '')
except: print('')" 2>/dev/null | tr -d '[:space:]'
}

info "Deploying Chain8 (precompile)..."
ADDR_PRE=$(deploy Chain8)
[ -n "$ADDR_PRE" ] && ok "Chain8           -> $ADDR_PRE" || die "Chain8 deploy failed"

info "Deploying Chain8_Opcode..."
ADDR_OP=$(deploy Chain8_Opcode)
[ -n "$ADDR_OP" ] && ok "Chain8_Opcode    -> $ADDR_OP" || die "Chain8_Opcode deploy failed"

sleep 1

bench() {
    local raw=$(timeout 60 cast call --rpc-url "$RPC" --from "$ACCOUNT" \
        "$1" "gasChain8()(uint256)" 2>&1 || true)
    python3 -c "v='${raw}'.split()[0].strip(); print(int(v,16) if v.startswith('0x') else int(v))" 2>/dev/null || echo ""
}

GAS_PRE=$(bench "$ADDR_PRE")
GAS_OP=$(bench "$ADDR_OP")

echo ""
echo -e "${BOLD}  ┌───────────────────────────────────────────────────┐${NC}"
echo -e "${BOLD}  │  8 chained VECOP ADD  (N=512, q=12289, ping-pong) │${NC}"
echo -e "${BOLD}  ├──────────────────────┬────────────────────────────┤${NC}"
printf   "  │  %-20s │  %24s  │\n" "Precompile (0x20)"  "${GAS_PRE:-FAIL} gas"
printf   "  │  %-20s │  %24s  │\n" "Opcode     (0x4c)"  "${GAS_OP:-FAIL} gas"
echo -e "${BOLD}  ├──────────────────────┼────────────────────────────┤${NC}"
if [ -n "$GAS_PRE" ] && [ -n "$GAS_OP" ]; then
    printf "  │  %-20s │  %24s  │\n" "Per call (precomp)" "$((GAS_PRE / 8)) gas"
    printf "  │  %-20s │  %24s  │\n" "Per call (opcode)"  "$((GAS_OP / 8)) gas"
fi
echo -e "${BOLD}  └──────────────────────┴────────────────────────────┘${NC}"
echo ""
