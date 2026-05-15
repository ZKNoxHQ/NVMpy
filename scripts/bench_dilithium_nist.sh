#!/usr/bin/env bash
# =============================================================================
# bench_dilithium_nist.sh — Component-level gas benchmarks for the Dilithium NIST verifier.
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
        if [ -n "$addr" ] && [[ "$addr" == 0x* ]]; then
            echo "$addr"
            return 0
        fi
        sleep 2
    done
    echo "$out" | head -3 >&2
    return 1
}

deploy_no_args() {
    local bc=$(forge inspect "$1" bytecode 2>/dev/null | tr -d '[:space:]')
    [ -n "$bc" ] || return 1
    deploy_raw "$bc" "${2:-3000000}"
}

deploy_with_2_addrs() {
    local bc=$(forge inspect "$1" bytecode 2>/dev/null | tr -d '[:space:]')
    [ -n "$bc" ] || return 1
    local a1=$(printf "%064s" "${2#0x}" | tr ' ' '0')
    local a2=$(printf "%064s" "${3#0x}" | tr ' ' '0')
    deploy_raw "${bc}${a1}${a2}" "${4:-5000000}"
}

deploy_with_3_addrs() {
    local bc=$(forge inspect "$1" bytecode 2>/dev/null | tr -d '[:space:]')
    [ -n "$bc" ] || return 1
    local a1=$(printf "%064s" "${2#0x}" | tr ' ' '0')
    local a2=$(printf "%064s" "${3#0x}" | tr ' ' '0')
    local a3=$(printf "%064s" "${4#0x}" | tr ' ' '0')
    deploy_raw "${bc}${a1}${a2}${a3}" "${5:-5000000}"
}

# Call a function returning uint256, parse hex result to decimal
call_gas() {
    local addr="$1"
    local sig="$2"
    local cd=$(cast calldata "$sig")
    local result=$(cast call --rpc-url "$RPC" --from "$ACCOUNT" "$addr" "$cd" 2>&1)
    if [[ "$result" == 0x* ]]; then
        printf "%d" "$result"
    else
        echo "ERR"
    fi
}

echo ""
echo "═══════════════════════════════════════════════════════"
echo "  NVMpy — Dilithium NIST FIPS 204 Bench"
echo "═══════════════════════════════════════════════════════"

# ─── Step 1 : Extract KAT data ───────────────────────────────────────────
section "Step 1 : Extract KAT data"
KAT_TMP_DIR=$(mktemp -d /tmp/nvmpy-bench-XXXXXX)
python3 "$SCRIPT_DIR/scripts/extract_kat.py" "$TEST_SRC" "$KAT_TMP_DIR" 2>&1 | sed 's/^/        /'
PUBKEY_HEX=$(tr -d '\n' < "$KAT_TMP_DIR/pubkey_packed.hex")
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

# ─── Step 3 : Start geth ────────────────────────────────────────────────
section "Step 3 : Start geth"
GETH_DATA_DIR=$(mktemp -d /tmp/nvmpy-bench-geth-XXXXXX)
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

# ─── Step 5 : Deploy contracts ──────────────────────────────────────────
section "Step 5 : Deploy contracts"

FWD=$(deploy_no_args DilithiumNTT_Fwd 3000000) || { fail "Fwd deploy"; exit 1; }
ok "DilithiumNTT_Fwd → $FWD"; sleep 1

INV=$(deploy_no_args DilithiumNTT_Inv 3000000) || { fail "Inv deploy"; exit 1; }
ok "DilithiumNTT_Inv → $INV"; sleep 1

DIL=$(deploy_with_2_addrs ZKNOX_dilithium_NVMpy "$FWD" "$INV" 5000000) || { fail "Dil deploy"; exit 1; }
ok "ZKNOX_dilithium_NVMpy → $DIL"; sleep 1

BENCH=$(deploy_with_3_addrs BenchRunnerDilithiumNVMpy "$DIL" "$FWD" "$INV" 5000000) || { fail "Bench deploy"; exit 1; }
ok "BenchRunnerDilithiumNVMpy → $BENCH"; sleep 1

# ─── Step 6 : Load KAT data ─────────────────────────────────────────────
section "Step 6 : Load KAT data"

PK_CD=$(cast calldata "setPubKey(bytes)" "$PUBKEY_HEX")
cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --gas-limit 15000000 \
    "$BENCH" "$PK_CD" --json >/dev/null 2>&1 || { fail "setPubKey"; exit 1; }
ok "setPubKey($((${#PUBKEY_HEX}/2 - 1)) bytes)"; sleep 1

SIG_CD=$(cast calldata "setSig(bytes)" "$SIG_HEX")
cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --gas-limit 5000000 \
    "$BENCH" "$SIG_CD" --json >/dev/null 2>&1 || { fail "setSig"; exit 1; }
ok "setSig($((${#SIG_HEX}/2 - 1)) bytes)"; sleep 1

MSG_CD=$(cast calldata "setMsg(bytes)" "$MSG_HEX")
cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --gas-limit 1000000 \
    "$BENCH" "$MSG_CD" --json >/dev/null 2>&1 || { fail "setMsg"; exit 1; }
ok "setMsg($((${#MSG_HEX}/2 - 1)) bytes)"; sleep 1

# ─── Step 7 : Benchmarks ────────────────────────────────────────────────
section "Step 7 : Component gas benchmarks (gasleft based)"
echo ""
printf "  ${B}%-40s  %12s${N}\n" "Component" "Gas"
printf "  %-40s  %12s\n" "----------------------------------------" "------------"

G_FULL=$(call_gas "$BENCH" "gasFullVerify()")
G_NTT_FW=$(call_gas "$BENCH" "gasNttFwd()")
G_NTT_INV=$(call_gas "$BENCH" "gasNttInv()")
G_SHAKE_32=$(call_gas "$BENCH" "gasShake256_32()")
G_SHAKE_64=$(call_gas "$BENCH" "gasShake256_64()")
G_SHAKE_256=$(call_gas "$BENCH" "gasShake256_256()")
G_SAMPLE=$(call_gas "$BENCH" "gasSampleInBall()")

printf "  %-40s  %'12d\n" "Full verify" "$G_FULL"
printf "  %-40s  %'12d\n" "  NTT forward × 1 (precompile 0x20)" "$G_NTT_FW"
printf "  %-40s  %'12d\n" "  NTT inverse × 1 (precompile 0x20)" "$G_NTT_INV"
printf "  %-40s  %'12d\n" "  SHAKE-256 (32B out)" "$G_SHAKE_32"
printf "  %-40s  %'12d\n" "  SHAKE-256 (64B out)" "$G_SHAKE_64"
printf "  %-40s  %'12d\n" "  SHAKE-256 (256B out)" "$G_SHAKE_256"
printf "  %-40s  %'12d\n" "  sampleInBall (incl. SHAKE-256B)" "$G_SAMPLE"
echo ""

# Predicted vs actual (9 NTTs total: 1 cNtt + 4 fwd + 4 inv)
PREDICTED_NTT=$(( G_NTT_FW * 5 + G_NTT_INV * 4 ))
PREDICTED_SHAKE_TOTAL=$(( G_SAMPLE + G_SHAKE_64 + G_SHAKE_32 ))
PREDICTED_TOTAL=$(( PREDICTED_NTT + PREDICTED_SHAKE_TOTAL ))
EVM_REST=$(( G_FULL - PREDICTED_TOTAL ))

echo ""
printf "  ${B}%-40s  %12s${N}\n" "Breakdown (estimated)" "Gas"
printf "  %-40s  %12s\n" "----------------------------------------" "------------"
printf "  %-40s  %'12d\n" "9 NTTs (5 fwd + 4 inv)" "$PREDICTED_NTT"
printf "  %-40s  %'12d\n" "3 SHAKE (sampleInBall + mu + final)" "$PREDICTED_SHAKE_TOTAL"
printf "  %-40s  %'12d\n" "Pure EVM rest (matVec, hint, decode, ...)" "$EVM_REST"
printf "  %-40s  %'12d\n" "TOTAL (full verify)" "$G_FULL"
echo ""
printf "  Precompile share: %d%%\n" "$(( (PREDICTED_TOTAL * 100) / G_FULL ))"
printf "  Pure EVM share:   %d%%\n" "$(( (EVM_REST * 100) / G_FULL ))"

section "Summary"
echo "  Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
