#!/usr/bin/env bash
set -euo pipefail

# ======================================================================
# run_falcon_kat_on_ethrex.sh
#
# End-to-end Falcon-NIST signature verification on ethrex with VECOP (0x20)
# and SHAKE-256 (0x21) precompiles.
#
# Steps:
#   1. Start ethrex --dev (with vecop_avx2 by default)
#   2. Sanity-check 0x20 (VECOP) and 0x21 (SHAKE) via RPC
#   3. forge build the contracts
#   4. Deploy ZKNOX_falcon_NVMpy + ZKNOX_falcon_NVMpy_KATWrapper
#   5. For each KAT vector (up to N_MAX), call verifyKAT(pk, sm, mlen)
#   6. Report PASS/FAIL + gas cost
#
# Requires: forge, cast (Foundry), python3.
#
# Usage:
#   ./run_falcon_kat_on_ethrex.sh                       # 1 vector (smoke)
#   N_MAX=10 ./run_falcon_kat_on_ethrex.sh              # 10 vectors
#   N_MAX=100 ./run_falcon_kat_on_ethrex.sh             # full KAT suite
#   FEATURES="" ./run_falcon_kat_on_ethrex.sh           # pure-Rust kernel
#   KEEP_RUNNING=1 ./run_falcon_kat_on_ethrex.sh
# ======================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
FOUNDRY_DIR="$SCRIPT_DIR/foundry"
KAT_FILE="$SCRIPT_DIR/kat/falcon512-KAT.rsp"
ETHREX_DIR="${ETHREX_DIR:-$HOME/Desktop/github/ethrex}"
FEATURES="${FEATURES:-vecop_avx2}"
N_MAX="${N_MAX:-1}"
RPC="http://localhost:8545"
DEPLOYER_KEY="${DEPLOYER_KEY:-0x941e103320615d394a55708be13e45994c7d93b932b064dbcb2b511fe3254e2e}"
LOG=/tmp/ethrex_falcon_kat.log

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
echo -e "${BOLD}  Falcon-NIST KAT verification on ethrex${NC}"
echo -e "${BOLD}=========================================================${NC}"
echo "  ethrex dir:  $ETHREX_DIR"
echo "  foundry dir: $FOUNDRY_DIR"
echo "  features:    ${FEATURES:-default}"
echo "  KAT file:    $KAT_FILE"
echo "  N_MAX:       $N_MAX"
echo ""

# ── Prereqs ───────────────────────────────────────────────────
command -v forge >/dev/null || fail "forge not found (install Foundry)"
command -v cast  >/dev/null || fail "cast not found (install Foundry)"
[ -d "$ETHREX_DIR" ] || fail "ETHREX_DIR not found: $ETHREX_DIR"
[ -f "$KAT_FILE" ]   || fail "KAT file not found: $KAT_FILE"

if ss -tln 2>/dev/null | grep -q ":8545 "; then
    fail "Port 8545 already in use — run: pkill -f 'cargo run' ; sleep 2"
fi

# ── Step 1: Start ethrex ─────────────────────────────────────
info "Step 1: starting ethrex --dev (features: ${FEATURES:-default}, logs → $LOG)"
cd "$ETHREX_DIR"
if [ -n "$FEATURES" ]; then
    nohup cargo run --release --features "$FEATURES" -- --dev --datadir memory > "$LOG" 2>&1 &
else
    nohup cargo run --release -- --dev --datadir memory > "$LOG" 2>&1 &
fi
ETHREX_PID=$!

info "Waiting for RPC (up to 180s)"
for i in $(seq 1 180); do
    if curl -s -X POST "$RPC" -H "Content-Type: application/json" \
        -d '{"jsonrpc":"2.0","method":"eth_blockNumber","params":[],"id":1}' 2>/dev/null \
        | grep -q '"result"'; then
        ok "RPC ready after ${i}s"; break
    fi
    if ! kill -0 "$ETHREX_PID" 2>/dev/null; then
        fail "ethrex exited unexpectedly — check $LOG"
    fi
    [ "$i" = "180" ] && fail "RPC did not come up in 180s — check $LOG"
    sleep 1
done

# ── Step 2: Precompile sanity (0x20 + 0x21) ──────────────────
info "Step 2: precompile sanity"

# VECOP: ADD N=4 → [11,22,33,44]
VECOP_PAYLOAD=$(python3 -c '
import sys
header = b"\x00" * 31 + b"+"
mod = (0).to_bytes(32, "big")
bit = (2).to_bytes(32, "big")
lanes = b"".join(v.to_bytes(4, "big") for v in [1,2,3,4,10,20,30,40])
sys.stdout.write("0x" + (header + mod + bit + lanes).hex())
')
VECOP_RESP=$(cast call --rpc-url "$RPC" 0x0000000000000000000000000000000000000020 "$VECOP_PAYLOAD")
[ "$VECOP_RESP" = "0x0000000b00000016000000210000002c" ] \
    || fail "VECOP regression at 0x20: $VECOP_RESP"
ok "  VECOP at 0x20 OK"

# SHAKE-256(""): first 32 bytes
SHAKE_PAYLOAD=$(python3 -c '
import sys
mode = (256).to_bytes(32, "big")
ol   = (32).to_bytes(32, "big")
sys.stdout.write("0x" + (mode + ol).hex())
')
SHAKE_RESP=$(cast call --rpc-url "$RPC" 0x0000000000000000000000000000000000000021 "$SHAKE_PAYLOAD")
[ "$SHAKE_RESP" = "0x46b9dd2b0ba88d13233b3feb743eeb243fcd52ea62b81b82b50c27646ed5762f" ] \
    || fail "SHAKE regression at 0x21: $SHAKE_RESP"
ok "  SHAKE-256 at 0x21 OK"

# ── Step 3: forge build ──────────────────────────────────────
info "Step 3: forge build"
cd "$FOUNDRY_DIR"
forge build --silent 2>&1 | tail -3 || fail "forge build failed"
ok "  Contracts compiled"

# ── Step 4: Deploy ZKNOX_falcon_NVMpy + KATWrapper ───────────
info "Step 4: deploying contracts"

# Disable `set -e` locally so forge create's exit code doesn't kill us
# before we get to inspect the output.
set +e
DEPLOY_OUT=$(forge create \
    --rpc-url "$RPC" \
    --private-key "$DEPLOYER_KEY" \
    --broadcast \
    src/falcon_nist/ZKNOX_falcon_NVMpy.sol:ZKNOX_falcon_NVMpy \
    2>&1)
DEPLOY_RC=$?
set -e
if [ "$DEPLOY_RC" -ne 0 ] || ! echo "$DEPLOY_OUT" | grep -q "Deployed to:"; then
    echo "$DEPLOY_OUT" | tail -20
    fail "ZKNOX_falcon_NVMpy deploy failed (exit $DEPLOY_RC)"
fi
FALCON_ADDR=$(echo "$DEPLOY_OUT" | grep -oE "Deployed to: 0x[0-9a-fA-F]+" | awk '{print $3}')
ok "  ZKNOX_falcon_NVMpy at $FALCON_ADDR"

# IMPORTANT: forge create's `--constructor-args` consumes ALL following
# positional values, so the contract spec MUST come before it.
set +e
DEPLOY_OUT=$(forge create \
    --rpc-url "$RPC" \
    --private-key "$DEPLOYER_KEY" \
    --broadcast \
    test/ZKNOX_falcon_NVMpy_KATWrapper.sol:ZKNOX_falcon_NVMpy_KATWrapper \
    --constructor-args "$FALCON_ADDR" \
    2>&1)
DEPLOY_RC=$?
set -e
if [ "$DEPLOY_RC" -ne 0 ] || ! echo "$DEPLOY_OUT" | grep -q "Deployed to:"; then
    echo "$DEPLOY_OUT" | tail -20
    fail "KATWrapper deploy failed (exit $DEPLOY_RC)"
fi
WRAPPER_ADDR=$(echo "$DEPLOY_OUT" | grep -oE "Deployed to: 0x[0-9a-fA-F]+" | awk '{print $3}')
ok "  ZKNOX_falcon_NVMpy_KATWrapper at $WRAPPER_ADDR"

# ── Step 5: Run KAT vectors ──────────────────────────────────
echo ""
info "Step 5: running first $N_MAX KAT vector(s)"
echo ""

PASS=0
FAIL=0
GAS_TOTAL=0
GAS_COUNT=0

# Read each line: "count mlen pk_hex sm_hex"
while read -r count mlen pk sm; do
    # Build calldata via cast (handles ABI encoding correctly)
    CD=$(cast calldata "verifyKAT(bytes,bytes,uint256)" "$pk" "$sm" "$mlen")

    # eth_call (view function — no gas charged, but we can estimate separately)
    RESULT=$(curl -s --max-time 120 -X POST "$RPC" -H "Content-Type: application/json" \
        -d "{\"jsonrpc\":\"2.0\",\"method\":\"eth_call\",\"params\":[{\"to\":\"$WRAPPER_ADDR\",\"data\":\"$CD\",\"gas\":\"0x2faf080\"},\"latest\"],\"id\":1}")

    IS_TRUE=$(echo "$RESULT" | python3 -c '
import json, sys
out = json.load(sys.stdin)
if "error" in out:
    print("ERROR:" + out["error"].get("message","")[:120])
else:
    r = out.get("result", "0x")
    try:
        v = int(r, 16) if r != "0x" else 0
        print("TRUE" if v == 1 else f"FALSE({r})")
    except ValueError:
        print(f"BAD({r})")
')

    if [ "$IS_TRUE" = "TRUE" ]; then
        # Estimate gas for stats
        GAS_HEX=$(curl -s --max-time 120 -X POST "$RPC" -H "Content-Type: application/json" \
            -d "{\"jsonrpc\":\"2.0\",\"method\":\"eth_estimateGas\",\"params\":[{\"to\":\"$WRAPPER_ADDR\",\"data\":\"$CD\"}],\"id\":1}" \
            | python3 -c 'import json,sys; print(json.load(sys.stdin).get("result","0x0"))')
        GAS_DEC=$(printf "%d" "$GAS_HEX" 2>/dev/null || echo 0)
        if [ "$GAS_DEC" -gt 0 ]; then
            GAS_TOTAL=$((GAS_TOTAL + GAS_DEC))
            GAS_COUNT=$((GAS_COUNT + 1))
        fi
        printf "  ${GREEN}\u2713${NC} KAT #%-3d  pk=%dB  sm=%dB  mlen=%-3d  gas=%'d\n" \
            "$count" "$(( (${#pk} - 2) / 2 ))" "$(( (${#sm} - 2) / 2 ))" "$mlen" "$GAS_DEC"
        PASS=$((PASS + 1))
    else
        printf "  ${RED}\u2717${NC} KAT #%-3d  %s\n" "$count" "$IS_TRUE"
        FAIL=$((FAIL + 1))
    fi
done < <(python3 "$SCRIPT_DIR/parse_kat.py" "$KAT_FILE" "$N_MAX")

echo ""
echo -e "${BOLD}─────────────────────────────────────────────────────${NC}"
printf "  Total: ${GREEN}PASS=%d${NC}  ${RED}FAIL=%d${NC}\n" "$PASS" "$FAIL"
if [ "$GAS_COUNT" -gt 0 ]; then
    AVG=$((GAS_TOTAL / GAS_COUNT))
    printf "  Avg gas per verify: %'d\n" "$AVG"
fi
echo -e "${BOLD}─────────────────────────────────────────────────────${NC}"
echo ""

if [ "${KEEP_RUNNING:-0}" = "1" ]; then
    info "KEEP_RUNNING=1 — leaving ethrex up at $RPC (PID $ETHREX_PID)"
    info "  Falcon contract: $FALCON_ADDR"
    info "  KAT wrapper:     $WRAPPER_ADDR"
    info "  Kill manually:   kill $ETHREX_PID"
    trap - EXIT
fi

[ "$FAIL" -eq 0 ] || exit 1
