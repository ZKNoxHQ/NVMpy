#!/usr/bin/env bash
set -euo pipefail

# ======================================================================
# run_falcon_ntt_on_ethrex.sh
#
# End-to-end Falcon NTT test on ethrex with the VECOP precompile.
#
# Steps:
#   1. Start ethrex --dev with the vecop_avx2 feature.
#   2. Wait for RPC to come up.
#   3. Deploy FalconNTT_Packed via `forge create`.
#   4. Call `runAllTests()` via `cast call` (view function — no tx, no gas).
#   5. Call gas-bench functions to print per-NTT gas (forward + inverse).
#   6. Compare to the geth-fork numbers documented in NVMpy.
#
# Requires: forge, cast (Foundry), and the ethrex VECOP fork already
# installed (steps 1+2 from the porting plan).
#
# Usage:
#   ./run_falcon_ntt_on_ethrex.sh
#   ETHREX_DIR=/custom/path ./run_falcon_ntt_on_ethrex.sh
#   FEATURES="vecop_avx2" ./run_falcon_ntt_on_ethrex.sh   # default
#   FEATURES="" ./run_falcon_ntt_on_ethrex.sh             # pure-Rust kernel
#   KEEP_RUNNING=1 ./run_falcon_ntt_on_ethrex.sh
# ======================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
FOUNDRY_DIR="$SCRIPT_DIR/foundry"
ETHREX_DIR="${ETHREX_DIR:-$HOME/Desktop/github/ethrex}"
FEATURES="${FEATURES:-vecop_avx2}"
RPC="http://localhost:8545"
# Default funded account from ethrex's local-devnet genesis (private_keys_l1.txt)
DEPLOYER_KEY="${DEPLOYER_KEY:-0x941e103320615d394a55708be13e45994c7d93b932b064dbcb2b511fe3254e2e}"
LOG=/tmp/ethrex_falcon.log

CYAN='\033[0;36m'; GREEN='\033[0;32m'; RED='\033[0;31m'
YELLOW='\033[0;33m'; BOLD='\033[1m'; NC='\033[0m'
info()  { echo -e "${CYAN}[INFO]${NC}  $*"; }
ok()    { echo -e "${GREEN}[ OK ]${NC}  $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
fail()  { echo -e "${RED}[FAIL]${NC}  $*"; cleanup; exit 1; }

ETHREX_PID=""
cleanup() {
    if [ -n "${ETHREX_PID:-}" ] && [ "${KEEP_RUNNING:-0}" != "1" ]; then
        info "Stopping ethrex (PID $ETHREX_PID)"
        kill "$ETHREX_PID" 2>/dev/null || true
        wait "$ETHREX_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT INT TERM

echo ""
echo -e "${BOLD}=========================================================${NC}"
echo -e "${BOLD}  Falcon NTT (NVMpy) end-to-end test on ethrex${NC}"
echo -e "${BOLD}=========================================================${NC}"
echo "  ethrex dir:  $ETHREX_DIR"
echo "  foundry dir: $FOUNDRY_DIR"
echo "  features:    ${FEATURES:-(default)}"
echo "  rpc:         $RPC"
echo ""

# ----- Prereqs -----
command -v forge >/dev/null || fail "forge not found — install Foundry (https://book.getfoundry.sh/getting-started/installation)"
command -v cast  >/dev/null || fail "cast not found — install Foundry"
[ -d "$ETHREX_DIR" ] || fail "ETHREX_DIR not found: $ETHREX_DIR"
[ -f "$FOUNDRY_DIR/foundry.toml" ] || fail "foundry.toml not found in $FOUNDRY_DIR"

# ----- Port check -----
if ss -tln 2>/dev/null | grep -q ":8545 "; then
    fail "Port 8545 already in use — stop the existing process first"
fi

# ----- Start ethrex -----
info "Starting ethrex --dev (features: ${FEATURES:-default}, logs → $LOG)"
cd "$ETHREX_DIR"
if [ -n "$FEATURES" ]; then
    nohup cargo run --release --features "$FEATURES" -- --dev --datadir memory > "$LOG" 2>&1 &
else
    nohup cargo run --release -- --dev --datadir memory > "$LOG" 2>&1 &
fi
ETHREX_PID=$!
info "  PID: $ETHREX_PID"

# ----- Wait for RPC -----
info "Waiting for RPC (up to 180s)"
READY=0
for i in $(seq 1 180); do
    if curl -s -X POST "$RPC" -H "Content-Type: application/json" \
        -d '{"jsonrpc":"2.0","method":"eth_blockNumber","params":[],"id":1}' 2>/dev/null \
        | grep -q '"result"'; then
        READY=1
        ok "RPC ready after ${i}s"
        break
    fi
    if ! kill -0 "$ETHREX_PID" 2>/dev/null; then
        fail "ethrex exited unexpectedly — check $LOG"
    fi
    sleep 1
done
[ "$READY" = "1" ] || fail "RPC did not come up in 180s — check $LOG"

# ----- Confirm VECOP is live at 0x20 -----
info "Sanity check: VECOP at 0x20 — quick ADD"
# Build calldata for ADD N=4 (no mod, inBit=2): expects [11,22,33,44]
PAYLOAD=$(python3 -c '
import sys
header = b"\x00" * 31 + b"+"
modulus = (0).to_bytes(32, "big")
in_bit  = (2).to_bytes(32, "big")
lanes = b"".join(v.to_bytes(4, "big") for v in [1, 2, 3, 4, 10, 20, 30, 40])
sys.stdout.write("0x" + (header + modulus + in_bit + lanes).hex())
')
RESP=$(cast call --rpc-url "$RPC" 0x0000000000000000000000000000000000000020 "$PAYLOAD")
EXPECTED="0x0000000b00000016000000210000002c"
if [ "$RESP" != "$EXPECTED" ]; then
    fail "VECOP at 0x20 did not return the expected ADD result.\n  Expected: $EXPECTED\n  Got:      $RESP"
fi
ok "VECOP responds correctly at 0x20"

# ----- Build the Foundry project -----
info "Building Solidity contracts (forge build)"
cd "$FOUNDRY_DIR"
forge build --silent 2>&1 | tail -3 || fail "forge build failed"
ok "Solidity contracts compiled"

# ----- Deploy FalconNTT_Packed -----
info "Deploying FalconNTT_Packed to ethrex"
DEPLOY_OUT=$(forge create \
    --rpc-url "$RPC" \
    --private-key "$DEPLOYER_KEY" \
    --broadcast \
    src/falcon/FalconNTT_Packed.sol:FalconNTT_Packed \
    2>&1)
ADDR=$(echo "$DEPLOY_OUT" | grep -oE "Deployed to: 0x[0-9a-fA-F]+" | awk '{print $3}')
if [ -z "$ADDR" ]; then
    echo "$DEPLOY_OUT" | tail -10
    fail "Could not extract deployment address"
fi
ok "Deployed at $ADDR"

# ----- Run all view tests -----
info "Running FalconNTT_Packed.runAllTests() (6 unit tests in-contract)"
RESULT=$(cast call --rpc-url "$RPC" "$ADDR" \
    "runAllTests()(string)" 2>&1)
if echo "$RESULT" | grep -q "ALL PACKED NTT TESTS PASSED"; then
    ok "  $RESULT"
else
    echo "$RESULT"
    fail "Tests did not pass — possible mismatch between Solidity NTT and VECOP precompile"
fi

# ----- Individual tests -----
info "Per-test confirmation:"
for fn in testRoundtrip testZero testLinearity testRange testPolyMulIdentity testConvolution; do
    R=$(cast call --rpc-url "$RPC" "$ADDR" "$fn()(bool)")
    [ "$R" = "true" ] && ok "  $fn = true" || fail "  $fn = $R"
done

# ----- Gas readings -----
info "Gas readings:"
FWD_GAS=$(cast call --rpc-url "$RPC" "$ADDR" "gasNttForward()(uint256)" | awk '{print $1}')
INV_GAS=$(cast call --rpc-url "$RPC" "$ADDR" "gasNttInverse()(uint256)" | awk '{print $1}')
echo ""
echo -e "  ${BOLD}Forward NTT gas:  $FWD_GAS${NC}"
echo -e "  ${BOLD}Inverse NTT gas:  $INV_GAS${NC}"
echo ""
echo "  geth-fork reference (NVMpy README):"
echo "    Forward NTT:  ~16,513 gas"
echo "    Inverse NTT:  ~16,523 gas"
echo ""

# ----- Hash sanity (cross-check with geth) -----
info "NTT output hashes (compare against geth-fork values to confirm bit-exact):"
FWD_HASH=$(cast call --rpc-url "$RPC" "$ADDR" "nttForwardHash()(bytes32)")
INV_HASH=$(cast call --rpc-url "$RPC" "$ADDR" "nttInverseHash()(bytes32)")
echo "  forward: $FWD_HASH"
echo "  inverse: $INV_HASH"

echo ""
ok "Falcon NTT end-to-end test passed on ethrex"
echo ""

if [ "${KEEP_RUNNING:-0}" = "1" ]; then
    info "KEEP_RUNNING=1 — leaving ethrex up at $RPC (PID $ETHREX_PID)"
    info "  Deployed FalconNTT_Packed at $ADDR"
    info "  Kill manually:  kill $ETHREX_PID"
    trap - EXIT
fi
