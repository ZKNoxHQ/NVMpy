#!/usr/bin/env bash
set -euo pipefail

# ======================================================================
# bench_verify_direct.sh — Apple-to-apple benchmark with geth.
#
# Calls falcon.verify(msg, salt, s2_compact, ntth) DIRECTLY with the
# pre-cooked inputs from test_vectors_nist_falcon.json — same workflow as
# the geth `test_falcon_nvmpy.sh` script. Measures BOTH gasEstimate and
# real gasUsed (from a tx receipt), prints both, and breaks down by
# component (NTT fwd/inv, vecMul, hashToPoint).
#
# Prerequisites: ethrex running with vecop_avx2 + shake precompiles,
# Falcon contract deployed.
#
# Usage:
#   ./bench_verify_direct.sh [WRAPPER_DEPLOY=1]
#       WRAPPER_DEPLOY=1   redeploys ZKNOX_falcon_NVMpy first
#       JSON_PATH=...      override path to test_vectors_nist_falcon.json
#       FALCON_ADDR=...    skip deploy, use this address
# ======================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
FOUNDRY_DIR="$SCRIPT_DIR/foundry"
JSON_PATH="${JSON_PATH:-$SCRIPT_DIR/kat/test_vectors_nist_falcon.json}"
ETHREX_DIR="${ETHREX_DIR:-$HOME/Desktop/github/ethrex}"
RPC="${RPC:-http://localhost:8545}"
DEPLOYER_KEY="${DEPLOYER_KEY:-0x941e103320615d394a55708be13e45994c7d93b932b064dbcb2b511fe3254e2e}"

CYAN='\033[0;36m'; GREEN='\033[0;32m'; RED='\033[0;31m'
YELLOW='\033[0;33m'; BOLD='\033[1m'; NC='\033[0m'
info()  { echo -e "${CYAN}[INFO]${NC}  $*"; }
ok()    { echo -e "${GREEN}[ OK ]${NC}  $*"; }
fail()  { echo -e "${RED}[FAIL]${NC}  $*"; exit 1; }

echo ""
echo -e "${BOLD}=========================================================${NC}"
echo -e "${BOLD}  Falcon-NIST verify() direct bench (apple-to-apple geth)${NC}"
echo -e "${BOLD}=========================================================${NC}"
echo "  json: $JSON_PATH"
echo "  rpc:  $RPC"
echo ""

[ -f "$JSON_PATH" ] || fail "JSON not found: $JSON_PATH"

command -v cast >/dev/null || fail "cast not found"
command -v forge >/dev/null || fail "forge not found"

# ----- Ensure ethrex is reachable -----
if ! curl -s --max-time 5 -X POST "$RPC" -H "Content-Type: application/json" \
    -d '{"jsonrpc":"2.0","method":"eth_blockNumber","params":[],"id":1}' \
    | grep -q '"result"'; then
    fail "RPC not reachable at $RPC — start ethrex first"
fi

# ----- Deploy or reuse Falcon contract -----
if [ -z "${FALCON_ADDR:-}" ]; then
    info "Deploying ZKNOX_falcon_NVMpy"
    cd "$FOUNDRY_DIR"
    forge build --silent 2>&1 | tail -3 || fail "forge build failed"

    set +e
    DEPLOY_OUT=$(forge create \
        --rpc-url "$RPC" \
        --private-key "$DEPLOYER_KEY" \
        --broadcast \
        src/falcon_nist/ZKNOX_falcon_NVMpy.sol:ZKNOX_falcon_NVMpy 2>&1)
    DEPLOY_RC=$?
    set -e
    if [ "$DEPLOY_RC" -ne 0 ] || ! echo "$DEPLOY_OUT" | grep -q "Deployed to:"; then
        echo "$DEPLOY_OUT" | tail -10
        fail "deploy failed"
    fi
    FALCON_ADDR=$(echo "$DEPLOY_OUT" | grep -oE "Deployed to: 0x[0-9a-fA-F]+" | awk '{print $3}')
fi
ok "Falcon at $FALCON_ADDR"

# ----- Extract KAT #0 from JSON and build calldata -----
info "Reading KAT #0 from JSON"
read -r MSG SALT S2 PKC <<< "$(python3 <<PY
import json
v = json.load(open("$JSON_PATH"))[0]
print(f"0x{v['msg_hex']} 0x{v['salt_hex']} "
      f"[{','.join(str(x) for x in v['s2'])}] "
      f"[{','.join(str(x) for x in v['pkc'])}]")
PY
)"

# ----- Build calldata via cast -----
CD=$(cast calldata "verify(bytes,bytes,uint256[],uint256[])" "$MSG" "$SALT" "$S2" "$PKC")

echo ""

# ----- Sanity: verify returns true -----
info "Sanity: verify() returns true on KAT #0"
RES=$(cast call --rpc-url "$RPC" "$FALCON_ADDR" "$CD" 2>&1)
if [ "$(printf '%d' "$RES" 2>/dev/null || echo 0)" != "1" ]; then
    echo "  result: $RES"
    fail "verify returned non-true"
fi
ok "  verify == true"

echo ""
info "Gas readings (apple-to-apple with geth's test_falcon_nvmpy.sh):"
echo ""

# ----- eth_estimateGas (matches `cast estimate` in geth script) -----
EST_GAS=$(cast estimate --rpc-url "$RPC" --from "$(cast wallet address $DEPLOYER_KEY)" "$FALCON_ADDR" "$CD" 2>&1)
printf "  %-40s = %s\n" "verify(...)  estimateGas" "$EST_GAS"

# ----- Real gas (vraie tx, receipt) -----
TX_OUT=$(cast send --rpc-url "$RPC" --private-key "$DEPLOYER_KEY" \
    --gas-limit 5000000 "$FALCON_ADDR" "$CD" --json)
GAS_USED=$(echo "$TX_OUT" | python3 -c 'import json,sys; r=json.load(sys.stdin); print(int(r["gasUsed"],16))')
# intrinsic = 21000 + zero/non-zero bytes
INTR=$(python3 -c "
data = bytes.fromhex('$CD'[2:])
print(21000 + sum(16 if b else 4 for b in data))
")
EXEC=$((GAS_USED - INTR))
printf "  %-40s = %d  (intrinsic=%d, execution=%d)\n" "verify(...)  receipt gasUsed" "$GAS_USED" "$INTR" "$EXEC"

echo ""

# ----- Component breakdown -----
info "Component breakdown:"
G=$(cast call --rpc-url "$RPC" "$FALCON_ADDR" "gasNttFwdPacked()(uint256)" | awk '{print $1}')
printf "  %-40s = %s\n" "gasNttFwdPacked"  "$G"
G=$(cast call --rpc-url "$RPC" "$FALCON_ADDR" "gasNttInvPacked()(uint256)" | awk '{print $1}')
printf "  %-40s = %s\n" "gasNttInvPacked"  "$G"
G=$(cast call --rpc-url "$RPC" "$FALCON_ADDR" "gasVecMulModPacked()(uint256)" | awk '{print $1}')
printf "  %-40s = %s\n" "gasVecMulModPacked" "$G"
# hashToPoint with REAL salt/msg from KAT (not arbitrary)
G=$(cast call --rpc-url "$RPC" "$FALCON_ADDR" "gasHashToPoint(bytes,bytes)(uint256)" "$SALT" "$MSG" | awk '{print $1}')
printf "  %-40s = %s\n" "gasHashToPoint (real KAT input)" "$G"

# halfMul kernel: needs s2 + pkc (real KAT inputs)
G=$(cast call --rpc-url "$RPC" "$FALCON_ADDR" "gasHalfMulKernel(uint256[],uint256[])(uint256)" "$S2" "$PKC" | awk '{print $1}')
printf "  %-40s = %s\n" "gasHalfMulKernel (real KAT inputs)" "$G"

echo ""
ok "Done"
echo ""
echo "Compare each line above with the equivalent geth output (test_falcon_nvmpy.sh Step 7)."
echo "If they match within ~5%, the precompile + Solidity behavior is identical between clients."
