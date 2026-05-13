#!/usr/bin/env bash
# Tests a single VECOP precompile call against running geth (port 8559).
# Run AFTER test_dilithium.sh (geth must already be running OR start one manually).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOLIDITY_DIR="$SCRIPT_DIR/solidity"
RPC="http://127.0.0.1:8559"

G='\033[0;32m'; R='\033[0;31m'; C='\033[0;36m'; B='\033[1m'; N='\033[0m'
ok()   { echo -e "  ${G}PASS${N}  $1"; }
fail() { echo -e "  ${R}FAIL${N}  $1"; }
die()  { echo -e "  ${R} ERR${N}  $*"; exit 1; }

cast block-number --rpc-url "$RPC" &>/dev/null || die "geth not on $RPC. Start one with: pkill geth; ./test_dilithium.sh & ; sleep 10 ; ./test_single_vecop.sh"
ACCOUNT=$(cast rpc --rpc-url "$RPC" eth_accounts | jq -r '.[0]')

cd "$SOLIDITY_DIR"
forge build 2>&1 | tail -3

BC=$(forge inspect SingleVecopCall bytecode 2>/dev/null | tr -d '[:space:]')
[ -n "$BC" ] || die "no SingleVecopCall bytecode"
OUT=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --create "$BC" --json 2>&1)
ADDR=$(echo "$OUT" | python3 -c "import sys,json;d=json.load(sys.stdin);print(d.get('contractAddress',''))" 2>/dev/null | tr -d '[:space:]')
[ -n "$ADDR" ] || die "deploy failed: $OUT"
ok "SingleVecopCall → $ADDR"

echo ""
echo -e "${B}── Test: ADD with N=128, inBit=7 (Dilithium convention) ──${N}"
R=$(timeout 60 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$ADDR" "callAdd_N128_inBit7()(uint256,uint256,uint256)" 2>&1)
echo "  raw output: $R"
echo "  expected:   first0=130 first1=132 retSize=512"

echo ""
echo -e "${B}── Test: ADD with N=256, inBit=8 (Falcon-like) ──${N}"
R=$(timeout 60 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$ADDR" "callAdd_N256_inBit8()(uint256,uint256,uint256)" 2>&1)
echo "  raw output: $R"
echo "  expected:   first0=258 first1=260 retSize=1024"
