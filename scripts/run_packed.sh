#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GETH_DIR="${GETH_DIR:-$HOME/go-ethereum}"
GETH_BIN="$GETH_DIR/build/bin/geth"
SOLIDITY_DIR="$SCRIPT_DIR/solidity"
GETH_PORT=8559
GETH_PID=""
GETH_DATA_DIR=""
PASS=0; FAIL=0

G='\033[0;32m'; R='\033[0;31m'; C='\033[0;36m'; B='\033[1m'; N='\033[0m'
ok()   { echo -e "  ${G}PASS${N}  $1"; PASS=$((PASS+1)); }
fail() { echo -e "  ${R}FAIL${N}  $1"; [ -n "${2:-}" ] && echo "        $2"; FAIL=$((FAIL+1)); }
info() { echo -e "  ${C}....${N}  $1"; }
die()  { echo -e "  ${R} ERR${N}  $*"; exit 1; }

cleanup() {
    [ -n "$GETH_PID" ] && kill "$GETH_PID" 2>/dev/null; wait "$GETH_PID" 2>/dev/null || true
    [ -n "$GETH_DATA_DIR" ] && rm -rf "$GETH_DATA_DIR" 2>/dev/null || true
}
trap cleanup EXIT

[ -f "$GETH_DIR/Makefile" ] || die "Not a geth tree: $GETH_DIR"
for t in forge cast jq python3; do command -v "$t" &>/dev/null || die "Missing: $t"; done

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${N}"
echo -e "${B}  FalconNTT — WHERE merge + zero-copy layout${N}"
echo -e "${B}═══════════════════════════════════════════════════════${N}"

echo ""
echo -e "${B}── Step 0 : Update precompile & rebuild geth ──${N}"
VMDIR="$GETH_DIR/core/vm"
cp "$SCRIPT_DIR/precompile/contracts_vecop.go"     "$VMDIR/"
cp "$SCRIPT_DIR/precompile/contracts_vecop_run.go"  "$VMDIR/"
info "Copied Go precompile files"

CONTRACTS="$VMDIR/contracts.go"
if ! grep -q 'vecOpPrecompile' "$CONTRACTS"; then
    for MAP in PrecompiledContractsOsaka PrecompiledContractsPrague PrecompiledContractsCancun; do
        AL=$(grep -n "$MAP = PrecompiledContracts{" "$CONTRACTS" | head -1 | cut -d: -f1)
        [ -n "$AL" ] && break
    done
    if [ -n "${AL:-}" ]; then
        CL=$(awk -v s="$AL" 'NR>=s{d+=gsub(/{/,"{");d-=gsub(/}/,"}")}NR>s&&d<=0{print NR;exit}' "$CONTRACTS")
        E='	common.BytesToAddress([]byte{0x20}): &vecOpPrecompile{}, // VECOP precompile'
        sed -i "${CL}i\\${E}" "$CONTRACTS"
        info "Registered precompile"
    fi
fi

cd "$GETH_DIR"
CGO_ENABLED=1 make geth 2>&1 | tail -3
[ -x "$GETH_BIN" ] || die "geth build failed"
ok "geth rebuilt with WHERE support"

echo ""
echo -e "${B}── Step 1 : Compile ──${N}"
(cd "$SOLIDITY_DIR" && forge build --force 2>&1 | tail -5)
ok "forge build"

echo ""
echo -e "${B}── Step 2 : Start geth ──${N}"
GETH_DATA_DIR="$(mktemp -d /tmp/nttwhere-XXXXXX)"
"$GETH_BIN" --dev --dev.period=0 --dev.gaslimit 500000000 --rpc.gascap 0 \
    --http --http.port="$GETH_PORT" --http.api="eth,net,web3,personal" \
    --datadir="$GETH_DATA_DIR" --verbosity=1 2>"$GETH_DATA_DIR/geth.log" &
GETH_PID=$!
RPC="http://127.0.0.1:$GETH_PORT"
for i in $(seq 1 30); do
    cast block-number --rpc-url "$RPC" &>/dev/null 2>&1 && break
    sleep 0.5; [ "$i" -eq 30 ] && die "geth timeout"
done
ACCOUNT=$(cast rpc --rpc-url "$RPC" eth_accounts | jq -r '.[0]')
ok "geth ready"

echo ""
echo -e "${B}── Step 3 : Deploy ──${N}"

deploy() {
    local bc=$(cd "$SOLIDITY_DIR" && forge inspect "$1" bytecode 2>/dev/null | tr -d '[:space:]')
    [ -n "$bc" ] || { echo ""; return 1; }
    local out
    for _a in 1 2 3 4 5; do
        out=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked \
            --create "$bc" --json 2>&1) && break; sleep 2
    done
    echo "$out" | python3 -c "
import sys,json
try: d=json.load(sys.stdin); print(d.get('contractAddress') or '')
except: print('')" 2>/dev/null | tr -d '[:space:]'
}

PACKED=$(deploy FalconNTT_Packed) && ok "FalconNTT_Packed -> $PACKED" || die "deploy failed"
YUL=$(deploy FalconNTT_Yul 2>/dev/null) && ok "FalconNTT_Yul    -> $YUL" \
    || { YUL=""; info "FalconNTT_Yul not available"; }
sleep 1

echo ""
echo -e "${B}── Step 4 : Tests ──${N}"

run_test() {
    local r=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$1" "${2}()" 2>&1) || true
    if echo "$r" | grep -qi "revert\|error\|Error"; then
        fail "$3" "$(echo "$r" | head -1)"
    else ok "$3"; fi
}

run_test "$PACKED" "testRoundtrip"       "Roundtrip"
run_test "$PACKED" "testZero"            "Zero"
run_test "$PACKED" "testLinearity"       "Linearity"
run_test "$PACKED" "testRange"           "Range"
run_test "$PACKED" "testPolyMulIdentity" "PolyMul identity"
run_test "$PACKED" "testConvolution"     "Convolution"
run_test "$PACKED" "runAllTests"         "runAllTests"

echo ""
echo -e "${B}── Step 5 : Cross-compatibility ──${N}"

POLY_ARGS=""
for i in $(seq 0 511); do
    POLY_ARGS="${POLY_ARGS}${POLY_ARGS:+,}$(( (i * 37 + 5) % 12289 ))"
done

if [ -n "$YUL" ]; then
    info "Packed vs Yul+VECOP forward..."
    FWD_P=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" \
        "$PACKED" "nttForward(uint256[])(uint256[])" "[${POLY_ARGS}]" 2>&1 || echo "ERROR")
    FWD_Y=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" \
        "$YUL" "nttFwdVecop(uint256[])(uint256[])" "[${POLY_ARGS}]" 2>&1 || echo "ERROR")
    if [ "$FWD_P" = "ERROR" ]; then fail "Packed forward failed"
    elif [ "$FWD_Y" = "ERROR" ]; then fail "Yul forward failed"
    elif [ "$FWD_P" = "$FWD_Y" ]; then ok "Forward: Packed == Yul+VECOP"
    else fail "Forward: Packed != Yul+VECOP"; fi

    if [ "$FWD_P" != "ERROR" ] && [ "$FWD_Y" != "ERROR" ]; then
        info "Inverse..."
        INV_P=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" \
            "$PACKED" "nttInverse(uint256[])(uint256[])" "$FWD_P" 2>&1 || echo "ERROR")
        INV_Y=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" \
            "$YUL" "nttInvVecop(uint256[])(uint256[])" "$FWD_Y" 2>&1 || echo "ERROR")
        if [ "$INV_P" = "ERROR" ] || [ "$INV_Y" = "ERROR" ]; then fail "Inverse failed"
        elif [ "$INV_P" = "$INV_Y" ]; then ok "Inverse: Packed == Yul+VECOP"
        else fail "Inverse: Packed != Yul+VECOP"; fi
    fi
else info "Yul not deployed — skip"; fi

echo ""
echo -e "${B}── Step 6 : Gas benchmarks ──${N}"
echo ""

bench() {
    [ -z "$1" ] && { echo ""; return; }
    local raw=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" \
        "$1" "${2}()(uint256)" 2>&1 || true)
    python3 -c "v='${raw}'.split()[0].strip(); print(int(v,16) if v.startswith('0x') else int(v))" 2>/dev/null || echo ""
}

P_FWD=$(bench "$PACKED" "gasNttForward")
P_INV=$(bench "$PACKED" "gasNttInverse")
Y_FWD=$(bench "${YUL:-}" "gasNttFwdYul")
Y_INV=$(bench "${YUL:-}" "gasNttInvYul")

echo -e "${B}  ┌──────────────┬──────────────┬──────────────┐${N}"
echo -e "${B}  │              │  Pure Yul    │    WHERE     │${N}"
echo -e "${B}  ├──────────────┼──────────────┼──────────────┤${N}"
printf   "  │ NTT forward  │ %12s │ %12s │\n" "${Y_FWD:-n/a}" "${P_FWD:-n/a}"
printf   "  │ NTT inverse  │ %12s │ %12s │\n" "${Y_INV:-n/a}" "${P_INV:-n/a}"
echo -e "${B}  └──────────────┴──────────────┴──────────────┘${N}"

if [ -n "$Y_FWD" ] && [ -n "$P_FWD" ] && [ "$P_FWD" -gt 0 ] 2>/dev/null; then
    R1=$(python3 -c "print(f'{int(${Y_FWD})/int(${P_FWD}):.2f}')")
    echo ""
    echo -e "  ${G}Ratio Pure Yul / WHERE = ${R1}×${N}"
fi

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${N}"
echo -e "${B}  Results: $PASS passed, $FAIL failed${N}"
echo -e "${B}═══════════════════════════════════════════════════════${N}"
echo ""
[ "$FAIL" -gt 0 ] && { echo "  Some tests FAILED."; exit 1; } || echo -e "  ${G}All tests PASSED.${N}"
