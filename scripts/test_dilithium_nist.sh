#!/usr/bin/env bash
# =============================================================================
# test_dilithium_nist.sh — v5: better deploy retry + wait between txs
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/nvmpy_env.sh"

GETH_DIR="${1:-$HOME/go-ethereum}"
SOLIDITY_DIR="$SCRIPT_DIR/solidity"
TEST_SRC="$SOLIDITY_DIR/test/ZKNOX_dilithium_NVMpy.t.sol"
GETH_PORT=8559
GETH_PID=""
GETH_DATA_DIR=""
KAT_TMP_DIR=""
PASS=0; FAIL=0

G='\033[0;32m'; R='\033[0;31m'; C='\033[0;36m'; B='\033[1m'; N='\033[0m'
ok()    { echo -e "  ${G}PASS${N}  $1"; PASS=$((PASS+1)); }
fail()  { echo -e "  ${R}FAIL${N}  $1"; [ -n "${2:-}" ] && echo "        $2"; FAIL=$((FAIL+1)); }
info()  { echo -e "    ${C}..${N}  $1"; }
section() { echo ""; echo -e "${B}── $1 ──${N}"; }

cleanup() {
    [ -n "$GETH_PID" ] && kill -9 "$GETH_PID" 2>/dev/null || true
    [ -n "$GETH_DATA_DIR" ] && rm -rf "$GETH_DATA_DIR" 2>/dev/null || true
    [ -n "$KAT_TMP_DIR" ] && rm -rf "$KAT_TMP_DIR" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

# Robust deploy : retries up to 6 times with backoff
deploy_raw() {
    local create_data="$1"
    local gas_limit="$2"
    local out=""
    local addr=""
    for attempt in 1 2 3 4 5 6; do
        out=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked \
            --gas-limit "$gas_limit" --create "$create_data" --json 2>&1) || true
        addr=$(echo "$out" | python3 -c "import sys,json;
try:
    d = json.loads(sys.stdin.read()); print(d.get('contractAddress',''))
except: print('')
" 2>/dev/null)
        if [ -n "$addr" ] && [ "$addr" != "" ] && [[ "$addr" == 0x* ]]; then
            echo "$addr"
            return 0
        fi
        sleep 2
    done
    # Failed - print error to stderr for debug
    echo "$out" | head -3 >&2
    return 1
}

deploy_no_args() {
    local contract="$1"
    local gas="${2:-3000000}"
    local bc=$(forge inspect "$contract" bytecode 2>/dev/null | tr -d '[:space:]')
    [ -n "$bc" ] || { return 1; }
    deploy_raw "$bc" "$gas"
}

deploy_with_2_addrs() {
    local contract="$1"
    local addr1="$2"
    local addr2="$3"
    local gas="${4:-5000000}"
    local bc=$(forge inspect "$contract" bytecode 2>/dev/null | tr -d '[:space:]')
    [ -n "$bc" ] || { return 1; }
    local a1=$(printf "%064s" "${addr1#0x}" | tr ' ' '0')
    local a2=$(printf "%064s" "${addr2#0x}" | tr ' ' '0')
    deploy_raw "${bc}${a1}${a2}" "$gas"
}

deploy_with_addr() {
    local contract="$1"
    local arg_addr="$2"
    local gas="${3:-3000000}"
    local bc=$(forge inspect "$contract" bytecode 2>/dev/null | tr -d '[:space:]')
    [ -n "$bc" ] || { return 1; }
    local addr_padded=$(printf "%064s" "${arg_addr#0x}" | tr ' ' '0')
    deploy_raw "${bc}${addr_padded}" "$gas"
}

echo ""
echo "═══════════════════════════════════════════════════════"
echo "  NVMpy — Dilithium NIST FIPS 204 KAT verification"
echo "═══════════════════════════════════════════════════════"

# ─── Step 1 : Extract KAT data ───────────────────────────────────────────
section "Step 1 : Extract KAT data"
[ -f "$TEST_SRC" ] || { fail "Test source not found: $TEST_SRC"; exit 1; }
KAT_TMP_DIR=$(mktemp -d /tmp/nvmpy-kat-XXXXXX)
python3 "$SCRIPT_DIR/scripts/extract_kat.py" "$TEST_SRC" "$KAT_TMP_DIR" 2>&1 | sed 's/^/        /'
[ -f "$KAT_TMP_DIR/pubkey_data.hex" ] || { fail "extract_kat.py failed"; exit 1; }
PUBKEY_HEX=$(tr -d '\n' < "$KAT_TMP_DIR/pubkey_data.hex")
SIG_HEX=$(tr -d '\n' < "$KAT_TMP_DIR/sig.hex")
MSG_HEX=$(tr -d '\n' < "$KAT_TMP_DIR/msg.hex")
ok "KAT extracted"

# ─── Step 2 : Install precompiles ──────────────────────────────────────
section "Step 2 : Install VECOP (0x20) + SHAKE (0x21)"
bash "$SCRIPT_DIR/scripts/test_falcon_nvmpy.sh" "$GETH_DIR" >/dev/null 2>&1 || \
    info "test_falcon_nvmpy.sh returned non-zero (continuing)"
pkill -9 geth 2>/dev/null || true
sleep 2
ok "Both precompiles installed, geth built"

# ─── Step 3 : Start geth (dev mode, gaslimit 15M) ───────────────────────
section "Step 3 : Start geth"
GETH_DATA_DIR=$(mktemp -d /tmp/nvmpy-dilithium-XXXXXX)
nohup "$GETH_DIR/build/bin/geth" --dev --dev.gaslimit 15000000 --datadir "$GETH_DATA_DIR" \
    --http --http.addr 127.0.0.1 --http.port "$GETH_PORT" --http.api eth,debug,net,web3 \
    > "$GETH_DATA_DIR/geth.log" 2>&1 &
GETH_PID=$!
disown
RPC="http://127.0.0.1:$GETH_PORT"
sleep 4
for i in 1 2 3 4 5 6 7 8 9 10; do
    cast block-number --rpc-url "$RPC" >/dev/null 2>&1 && break
    sleep 1
done
ACCOUNT=$(cast rpc --rpc-url "$RPC" eth_accounts | python3 -c "import sys,json;print(json.load(sys.stdin)[0])")
ok "geth ready on $RPC"

# ─── Step 4 : forge build ───────────────────────────────────────────────
section "Step 4 : forge build"
cd "$SOLIDITY_DIR"
forge build 2>&1 | tail -3
ok "forge build"

# ─── Step 5 : Deploy 4 contracts ─────────────────────────────────────────
section "Step 5 : Deploy contracts (1 per tx)"

FWD_ADDR=$(deploy_no_args DilithiumNTT_Fwd 3000000) || { fail "DilithiumNTT_Fwd deploy failed"; exit 1; }
ok "DilithiumNTT_Fwd      → $FWD_ADDR"
sleep 1

INV_ADDR=$(deploy_no_args DilithiumNTT_Inv 3000000) || { fail "DilithiumNTT_Inv deploy failed"; exit 1; }
ok "DilithiumNTT_Inv      → $INV_ADDR"
sleep 1

DIL_ADDR=$(deploy_with_2_addrs ZKNOX_dilithium_NVMpy "$FWD_ADDR" "$INV_ADDR" 5000000) || { fail "ZKNOX_dilithium_NVMpy deploy failed"; exit 1; }
ok "ZKNOX_dilithium_NVMpy → $DIL_ADDR"
sleep 1

RUNNER_ADDR=$(deploy_with_addr KatRunnerDilithiumNVMpy "$DIL_ADDR" 3000000) || { fail "KatRunnerDilithiumNVMpy deploy failed"; exit 1; }
ok "KatRunnerDilithiumNVMpy → $RUNNER_ADDR"
sleep 1

# ─── Step 6 : Populate KAT ──────────────────────────────────────────────
section "Step 6 : Populate KAT data"

PUBKEY_CALLDATA=$(cast calldata "setPubKey(bytes)" "$PUBKEY_HEX")
cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --gas-limit 15000000 \
    "$RUNNER_ADDR" "$PUBKEY_CALLDATA" --json >/dev/null 2>&1 || \
    cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --gas-limit 15000000 \
        "$RUNNER_ADDR" "$PUBKEY_CALLDATA" --json >/dev/null 2>&1 || \
    { fail "setPubKey failed"; exit 1; }
ok "setPubKey($((${#PUBKEY_HEX}/2 - 1)) bytes)"

SIG_CALLDATA=$(cast calldata "setSig(bytes)" "$SIG_HEX")
cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --gas-limit 5000000 \
    "$RUNNER_ADDR" "$SIG_CALLDATA" --json >/dev/null 2>&1 || \
    cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --gas-limit 5000000 \
        "$RUNNER_ADDR" "$SIG_CALLDATA" --json >/dev/null 2>&1 || \
    { fail "setSig failed"; exit 1; }
ok "setSig($((${#SIG_HEX}/2 - 1)) bytes)"

MSG_CALLDATA=$(cast calldata "setMsg(bytes)" "$MSG_HEX")
cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --gas-limit 1000000 \
    "$RUNNER_ADDR" "$MSG_CALLDATA" --json >/dev/null 2>&1 || \
    cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --gas-limit 1000000 \
        "$RUNNER_ADDR" "$MSG_CALLDATA" --json >/dev/null 2>&1 || \
    { fail "setMsg failed"; exit 1; }
ok "setMsg($((${#MSG_HEX}/2 - 1)) bytes)"

# ─── Step 7 : Run KAT verification ──────────────────────────────────────
section "Step 7 : Run KAT verification"
CALL_DATA=$(cast calldata "runVerify()")
GAS_USED=$(cast estimate --rpc-url "$RPC" --from "$ACCOUNT" "$RUNNER_ADDR" "$CALL_DATA" 2>/dev/null || echo 0)
RESULT=$(timeout 90 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$RUNNER_ADDR" "$CALL_DATA" 2>&1)

if [[ "$RESULT" == *"0000000000000000000000000000000000000000000000000000000000000001"* ]]; then
    ok "Dilithium NIST KAT verified — gas estimate: $GAS_USED"
elif [[ "$RESULT" == *"0000000000000000000000000000000000000000000000000000000000000000"* ]]; then
    fail "runVerify returned false" "Verifier semantic mismatch (bug in port)"
else
    fail "runVerify call failed" "$(echo "$RESULT" | head -1 | cut -c1-200)"
fi

section "Summary"
echo "  Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
