#!/usr/bin/env bash
# =============================================================================
# bench_dilithium_baseline.sh — Component-level gas benchmarks for the
# BASELINE pure-Yul Dilithium verifier (no precompiles).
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
    local create_data="$1"; local gas_limit="$2"
    local out=""; local addr=""
    for attempt in 1 2 3 4 5 6; do
        out=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked \
            --gas-limit "$gas_limit" --create "$create_data" --json 2>&1) || true
        addr=$(echo "$out" | python3 -c "import sys,json;
try:
    d = json.loads(sys.stdin.read()); print(d.get('contractAddress',''))
except: print('')
" 2>/dev/null)
        if [ -n "$addr" ] && [[ "$addr" == 0x* ]]; then echo "$addr"; return 0; fi
        sleep 2
    done
    echo "$out" | head -3 >&2; return 1
}

deploy_no_args() {
    local bc=$(forge inspect "$1" bytecode 2>/dev/null | tr -d '[:space:]')
    [ -n "$bc" ] || return 1
    deploy_raw "$bc" "${2:-3000000}"
}

call_gas() {
    local addr="$1"; local sig="$2"
    local cd=$(cast calldata "$sig")
    local result=$(cast call --rpc-url "$RPC" --from "$ACCOUNT" "$addr" "$cd" 2>&1)
    if [[ "$result" == 0x* ]]; then printf "%d" "$result"; else echo "ERR"; fi
}

echo ""
echo "═══════════════════════════════════════════════════════"
echo "  Baseline pure-Yul Dilithium — Component Bench"
echo "═══════════════════════════════════════════════════════"

# ─── Step 1 : Extract KAT data ───────────────────────────────────────────
section "Step 1 : Extract KAT data"
KAT_TMP_DIR=$(mktemp -d /tmp/baseline-bench-XXXXXX)
python3 "$SCRIPT_DIR/scripts/extract_kat.py" "$TEST_SRC" "$KAT_TMP_DIR" 2>&1 | sed 's/^/        /'
PUBKEY_HEX=$(tr -d '\n' < "$KAT_TMP_DIR/pubkey_data.hex")
SIG_HEX=$(tr -d '\n' < "$KAT_TMP_DIR/sig.hex")
MSG_HEX=$(tr -d '\n' < "$KAT_TMP_DIR/msg.hex")
ok "KAT extracted"

# ─── Step 2 : Build geth (no precompile install — pure baseline) ─────────
section "Step 2 : Build geth"
cd "$GETH_DIR"
CGO_ENABLED=1 go build -tags "$VECOP_GO_TAGS" -o build/bin/geth ./cmd/geth 2>&1 | tail -3
ok "geth built"

# ─── Step 3 : Start geth ────────────────────────────────────────────────
section "Step 3 : Start geth"
GETH_DATA_DIR=$(mktemp -d /tmp/baseline-bench-geth-XXXXXX)
nohup "$GETH_DIR/build/bin/geth" --dev --dev.gaslimit 15000000 --datadir "$GETH_DATA_DIR" \
    --http --http.addr 127.0.0.1 --http.port "$GETH_PORT" --http.api eth,debug,net,web3 \
    > "$GETH_DATA_DIR/geth.log" 2>&1 &
GETH_PID=$!
disown
RPC="http://127.0.0.1:$GETH_PORT"
sleep 4
for i in 1 2 3 4 5 6 7 8 9 10; do
    cast block-number --rpc-url "$RPC" >/dev/null 2>&1 && break; sleep 1
done
ACCOUNT=$(cast rpc --rpc-url "$RPC" eth_accounts | python3 -c "import sys,json;print(json.load(sys.stdin)[0])")
ok "geth ready on $RPC"

# ─── Step 4 : forge build ───────────────────────────────────────────────
section "Step 4 : forge build"
cd "$SOLIDITY_DIR"
forge build 2>&1 | tail -3
ok "forge build"

# ─── Step 5 : Deploy BenchRunnerDilithiumBaseline ───────────────────────
section "Step 5 : Deploy BenchRunnerDilithiumBaseline"
# The runner's constructor deploys ZKNOX_dilithium internally
BENCH=$(deploy_no_args BenchRunnerDilithiumBaseline 15000000) || { fail "deploy"; exit 1; }
ok "BenchRunnerDilithiumBaseline → $BENCH"; sleep 1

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
section "Step 7 : Component gas benchmarks (baseline, gasleft based)"
echo ""
printf "  ${B}%-45s  %12s${N}\n" "Component (BASELINE pure-Yul)" "Gas"
printf "  %-45s  %12s\n" "---------------------------------------------" "------------"

G_FULL=$(call_gas       "$BENCH" "gasFullVerify()")
G_NTT_FW=$(call_gas     "$BENCH" "gasNttFw()")
G_NTT_INV=$(call_gas    "$BENCH" "gasNttInv()")
G_SHAKE_32=$(call_gas   "$BENCH" "gasShake256_32()")
G_SHAKE_64=$(call_gas   "$BENCH" "gasShake256_64()")
G_SHAKE_256=$(call_gas  "$BENCH" "gasShake256_256()")
G_SAMPLE=$(call_gas     "$BENCH" "gasSampleInBall()")
G_USEHINT=$(call_gas    "$BENCH" "gasUseHint()")
G_MATVEC=$(call_gas     "$BENCH" "gasMatVec()")
G_VSUBMUL=$(call_gas    "$BENCH" "gasVecSubMulMod()")
G_EXPMAT=$(call_gas     "$BENCH" "gasExpandMat()")
G_EXPVEC=$(call_gas     "$BENCH" "gasExpandVec()")

printf "  %-45s  %'12d\n" "Full verify" "$G_FULL"
printf "  %-45s  %'12d\n" "  NTT forward × 1 (pure Yul)" "$G_NTT_FW"
printf "  %-45s  %'12d\n" "  NTT inverse × 1 (pure Yul)" "$G_NTT_INV"
printf "  %-45s  %'12d\n" "  SHAKE-256 (32B out, pure EVM)" "$G_SHAKE_32"
printf "  %-45s  %'12d\n" "  SHAKE-256 (64B out, pure EVM)" "$G_SHAKE_64"
printf "  %-45s  %'12d\n" "  SHAKE-256 (256B out, pure EVM)" "$G_SHAKE_256"
printf "  %-45s  %'12d\n" "  sampleInBall (streaming SHAKE)" "$G_SAMPLE"
printf "  %-45s  %'12d\n" "  useHintDilithium" "$G_USEHINT"
printf "  %-45s  %'12d\n" "  matVecProductDilithium (4×4 poly mul)" "$G_MATVEC"
printf "  %-45s  %'12d\n" "  vecSubMulMod (a - b*c, 256 entries)" "$G_VSUBMUL"
printf "  %-45s  %'12d\n" "  expandMat (decode pk.aHat)" "$G_EXPMAT"
printf "  %-45s  %'12d\n" "  expandVec (decode pk.t1)" "$G_EXPVEC"
echo ""

# Predicted breakdown (rough)
PRED_NTT=$(( G_NTT_FW * 5 + G_NTT_INV * 4 ))
PRED_SHAKE=$(( G_SAMPLE + G_SHAKE_64 + G_SHAKE_32 ))
PRED_KNOWN=$(( PRED_NTT + PRED_SHAKE + G_USEHINT + G_MATVEC + G_EXPMAT + G_EXPVEC + G_VSUBMUL * 4 ))
EVM_REST=$(( G_FULL - PRED_KNOWN ))

echo ""
printf "  ${B}%-45s  %12s${N}\n" "Breakdown (baseline)" "Gas"
printf "  %-45s  %12s\n" "---------------------------------------------" "------------"
printf "  %-45s  %'12d\n" "9 NTTs (pure Yul)" "$PRED_NTT"
printf "  %-45s  %'12d\n" "3 SHAKE (pure EVM)" "$PRED_SHAKE"
printf "  %-45s  %'12d\n" "useHintDilithium" "$G_USEHINT"
printf "  %-45s  %'12d\n" "matVecProductDilithium" "$G_MATVEC"
printf "  %-45s  %'12d\n" "expandMat + expandVec" "$(( G_EXPMAT + G_EXPVEC ))"
printf "  %-45s  %'12d\n" "vecSubMulMod × 4" "$(( G_VSUBMUL * 4 ))"
printf "  %-45s  %'12d\n" "Other (decode sig, norm check, SSTORE2 read..)" "$EVM_REST"
printf "  %-45s  %'12d\n" "TOTAL (baseline full verify)" "$G_FULL"

section "Summary"
echo "  Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
