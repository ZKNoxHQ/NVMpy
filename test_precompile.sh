#!/usr/bin/env bash
# =============================================================================
# test_precompile.sh — Build geth with VECOP precompile (0x20), test NTT
# Usage:  ./test_precompile.sh [GETH_DIR]
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/nvmpy_env.sh"
GETH_DIR="${1:-$HOME/go-ethereum}"
VMDIR="$GETH_DIR/core/vm"
SOLIDITY_DIR="$SCRIPT_DIR/solidity"
GETH_PORT=8559
GETH_PID=""
GETH_DATA_DIR=""
PASS=0; FAIL=0

G='\033[0;32m'; R='\033[0;31m'; C='\033[0;36m'; B='\033[1m'; N='\033[0m'
ok()   { echo -e "  ${G}PASS${N}  $1"; PASS=$((PASS+1)); }
fail() { echo -e "  ${R}FAIL${N}  $1"; [ -n "${2:-}" ] && echo "        $2"; FAIL=$((FAIL+1)); }
info() { echo -e "  ${C}  ..${N}  $1"; }
die()  { echo -e "  ${R} ERR${N}  $*"; exit 1; }

cleanup() {
    [ -n "$GETH_PID" ] && kill "$GETH_PID" 2>/dev/null; wait "$GETH_PID" 2>/dev/null || true
    [ -n "$GETH_DATA_DIR" ] && rm -rf "$GETH_DATA_DIR" 2>/dev/null || true
}
trap cleanup EXIT

[ -f "$VMDIR/evm.go" ] || die "Not a geth tree: $GETH_DIR"
for t in forge cast jq python3; do command -v "$t" &>/dev/null || die "Missing: $t"; done

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${N}"
echo -e "${B}  NVMpy — Precompile (0x20) NTT Test${N}"
echo -e "${B}═══════════════════════════════════════════════════════${N}"

# ── Integrate precompile ─────────────────────────────────────────
echo ""
echo -e "${B}── Step 1 : Integrate precompile ──${N}"
bash "$SCRIPT_DIR/gen_default_gas.sh"
cp "$SCRIPT_DIR/precompile/contracts_vecop.go"    "$VMDIR/"
cp "$SCRIPT_DIR/precompile/contracts_vecop_run.go" "$VMDIR/"
cp "$SCRIPT_DIR/precompile/contracts_vecop_run_avx2.go" "$VMDIR/"
rm -f "$VMDIR/contracts_vecop_cgo.go"
cp "$SCRIPT_DIR/precompile/vecop_gas_table.go"           "$VMDIR/"
cp "$SCRIPT_DIR/SHAKE/contracts_shake.go" "$VMDIR/" 2>/dev/null || true
CONTRACTS="$VMDIR/contracts.go"
if ! grep -q 'vecOpPrecompile' "$CONTRACTS"; then
    for MAP in PrecompiledContractsOsaka PrecompiledContractsPrague PrecompiledContractsCancun; do
        AL=$(grep -n "$MAP = PrecompiledContracts{" "$CONTRACTS" | head -1 | cut -d: -f1)
        [ -n "$AL" ] && break
    done
    if [ -n "${AL:-}" ]; then
        CL=$(awk -v s="$AL" 'NR>=s{d+=gsub(/{/,"{");d-=gsub(/}/,"}")}NR>s&&d<=0{print NR;exit}' "$CONTRACTS")
        sed -i "${CL}i\\\\tcommon.BytesToAddress([]byte{0x20}): \&vecOpPrecompile{}, // VECOP" "$CONTRACTS"
        info "Registered in $MAP"
    fi
fi
ok "Precompile integrated"

# ── Build geth ───────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 2 : Build geth ──${N}"
# Remove stale opcode files that conflict with precompile build
rm -f "$VMDIR/instructions_vecop.go"
rm -f "$VMDIR/contracts_vecop_cbench_test.go"
# Restore geth files that may have been patched by opcode integration
cd "$GETH_DIR"
git checkout core/vm/gas_table.go 2>/dev/null || true
git checkout core/vm/jump_table.go 2>/dev/null || true
git checkout core/vm/opcodes.go 2>/dev/null || true
git checkout params/protocol_params.go 2>/dev/null || true

# AVX2: install C kernel; otherwise remove it
if echo "$VECOP_GO_TAGS" | grep -q vecop_avx2; then
    cp "$SCRIPT_DIR/precompile/precompile_fast.c" "$VMDIR/"
    cp "$SCRIPT_DIR/precompile/precompile_fast.h" "$VMDIR/"
    cp "$SCRIPT_DIR/precompile/contracts_vecop_ckernel.go" "$VMDIR/"
    rm -f "$VMDIR/vecop_avx2.c" "$VMDIR/vecop_avx2.h"
    info "AVX2 kernel installed"
else
    rm -f "$VMDIR/vecop_avx2.c" "$VMDIR/vecop_avx2.h"
    rm -f "$VMDIR/precompile_fast.c" "$VMDIR/precompile_fast.h"
    rm -f "$VMDIR/contracts_vecop_ckernel.go"
    info "Pure Go build (no C kernel)"
fi

cd "$GETH_DIR"
set +e
BUILD_OUT=$(CGO_ENABLED=1 go build -tags "$VECOP_GO_TAGS" -o build/bin/geth ./cmd/geth 2>&1)
BUILD_RC=$?
set -e
echo "$BUILD_OUT" | tail -5
if [ $BUILD_RC -ne 0 ]; then
    echo "  Build errors:"
    echo "$BUILD_OUT" | grep -E "^#|error|undefined|cannot" | head -20
    die "geth build failed"
fi
GETH_BIN="$GETH_DIR/build/bin/geth"
[ -x "$GETH_BIN" ] || die "geth not built"
ok "geth built"

# ── Start geth ───────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 3 : Start geth ──${N}"
GETH_DATA_DIR="$(mktemp -d /tmp/nvmpy-pre-XXXXXX)"
"$GETH_BIN" --dev --dev.period=0 --dev.gaslimit 500000000 --rpc.gascap 0 \
    --http --http.port="$GETH_PORT" --http.api="eth,net,web3,personal" \
    --datadir="$GETH_DATA_DIR" --verbosity=1 2>"$GETH_DATA_DIR/geth.log" &
GETH_PID=$!
RPC="http://127.0.0.1:$GETH_PORT"
for i in $(seq 1 30); do cast block-number --rpc-url "$RPC" &>/dev/null 2>&1 && break; sleep 0.5; done
ACCOUNT=$(cast rpc --rpc-url "$RPC" eth_accounts | jq -r '.[0]')
ok "geth ready"

# ── Compile & Deploy ─────────────────────────────────────────────
echo ""
echo -e "${B}── Step 4 : Compile & deploy ──${N}"
cd "$SOLIDITY_DIR" && forge build --force 2>&1 | tail -3
ok "forge build"

deploy() {
    local bc=$(forge inspect "$1" bytecode 2>/dev/null | tr -d '[:space:]')
    [ -n "$bc" ] || { echo ""; return 1; }
    local out
    for _a in 1 2 3; do
        out=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --create "$bc" --json 2>&1) && break; sleep 2
    done
    echo "$out" | python3 -c "import sys,json;d=json.load(sys.stdin);print(d.get('contractAddress',''))" 2>/dev/null | tr -d '[:space:]'
}
PACKED=$(deploy FalconNTT_Packed) && ok "FalconNTT_Packed → $PACKED" || die "deploy"
YUL=$(deploy FalconNTT_Yul 2>/dev/null) && ok "FalconNTT_Yul    → $YUL" || YUL=""
sleep 1

# ── Tests ─────────────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 5 : Correctness tests ──${N}"
run_test() {
    local r=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$1" "${2}()" 2>&1) || true
    if echo "$r" | grep -qi "revert\|error"; then fail "$3" "$(echo "$r" | head -1 | cut -c1-80)"
    else ok "$3"; fi
}
run_test "$PACKED" "testRoundtrip"       "Roundtrip"
run_test "$PACKED" "testZero"            "Zero"
run_test "$PACKED" "testLinearity"       "Linearity"
run_test "$PACKED" "testRange"           "Range"
run_test "$PACKED" "testPolyMulIdentity" "PolyMul identity"
run_test "$PACKED" "testConvolution"     "Convolution"

# ── Gas ───────────────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 6 : Gas benchmarks ──${N}"
bench() {
    [ -z "$1" ] && { echo ""; return; }
    local raw=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$1" "${2}()(uint256)" 2>&1 || true)
    python3 -c "v='${raw}'.split()[0].strip();print(int(v,16) if v.startswith('0x') else int(v))" 2>/dev/null || echo ""
}
P_FWD=$(bench "$PACKED" "gasNttForward")
P_INV=$(bench "$PACKED" "gasNttInverse")
Y_FWD=""; Y_INV=""
[ -n "$YUL" ] && Y_FWD=$(bench "$YUL" "gasNttFwdYul") && Y_INV=$(bench "$YUL" "gasNttInvYul")

echo ""
printf "  %-20s %12s %12s\n" "" "Pure Yul" "Precompile"
printf "  %-20s %12s %12s\n" "NTT forward" "${Y_FWD:-n/a}" "${P_FWD:-err}"
printf "  %-20s %12s %12s\n" "NTT inverse" "${Y_INV:-n/a}" "${P_INV:-err}"

echo ""
echo -e "${B}  Results: $PASS passed, $FAIL failed${N}"
echo ""
[ "$FAIL" -gt 0 ] && exit 1 || true
