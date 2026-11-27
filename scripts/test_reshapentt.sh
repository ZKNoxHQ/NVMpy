#!/usr/bin/env bash
# =============================================================================
# test_reshapentt.sh — Test NTT reshape contracts (algebraic properties)
# Usage: ./test_reshapentt.sh [GETH_DIR]
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/nvmpy_env.sh"
GETH_DIR="${1:-$HOME/go-ethereum}"
VMDIR="$GETH_DIR/core/vm"
GETH_PORT=8567
GETH_PID=""
GETH_DATA_DIR=""
PASS=0; FAIL=0

B='\033[1m'; G='\033[0;32m'; R='\033[0;31m'; C='\033[0;36m'; N='\033[0m'
ok()   { echo -e "  ${G}PASS${N}  $*"; PASS=$((PASS+1)); }
fail() { echo -e "  ${R}FAIL${N}  $*"; FAIL=$((FAIL+1)); }
info() { echo -e "  ${C}  ..${N}  $*"; }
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
echo -e "${B}  NVMpy — Reshape NTT Algebraic Tests${N}"
echo -e "${B}═══════════════════════════════════════════════════════${N}"

# ── Step 1: Integrate precompile ──────────────────────────────────
echo ""
echo -e "${B}── Step 1 : Integrate precompile ──${N}"
bash "$SCRIPT_DIR/scripts/gen_default_gas.sh"
cp "$SCRIPT_DIR/precompile/contracts_vecop.go"    "$VMDIR/"
cp "$SCRIPT_DIR/precompile/contracts_vecop_run.go" "$VMDIR/"
cp "$SCRIPT_DIR/precompile/contracts_vecop_run_avx2.go" "$VMDIR/"
rm -f "$VMDIR/contracts_vecop_cgo.go"
cp "$SCRIPT_DIR/precompile/vecop_gas_table.go"     "$VMDIR/" 2>/dev/null || true
# Clean stale opcode files
rm -f "$VMDIR/instructions_vecop.go" "$VMDIR/vecop_avx2.c" "$VMDIR/vecop_avx2.h"
rm -f "$VMDIR/contracts_vecop_cbench_test.go"

# AVX2: install C kernel; otherwise remove it
if echo "$VECOP_GO_TAGS" | grep -q vecop_avx2; then
    cp "$SCRIPT_DIR/precompile/precompile_fast.c" "$VMDIR/vecop_avx2.c"
    cp "$SCRIPT_DIR/precompile/precompile_fast.h" "$VMDIR/vecop_avx2.h"
    cp "$SCRIPT_DIR/precompile/contracts_vecop_ckernel.go" "$VMDIR/"
    info "AVX2 kernel installed"
else
    rm -f "$VMDIR/precompile_fast.c" "$VMDIR/precompile_fast.h" "$VMDIR/vecop_avx2.c" "$VMDIR/vecop_avx2.h"
    rm -f "$VMDIR/contracts_vecop_ckernel.go"
fi
cd "$GETH_DIR"
git checkout core/vm/gas_table.go 2>/dev/null || true
git checkout core/vm/jump_table.go 2>/dev/null || true
git checkout core/vm/opcodes.go 2>/dev/null || true
git checkout params/protocol_params.go 2>/dev/null || true

# Register precompile
CONTRACTS="$VMDIR/contracts.go"
if ! grep -q 'vecOpPrecompile' "$CONTRACTS"; then
    for MAP in PrecompiledContractsOsaka PrecompiledContractsPrague PrecompiledContractsCancun; do
        AL=$(grep -n "$MAP = PrecompiledContracts{" "$CONTRACTS" | head -1 | cut -d: -f1)
        [ -n "$AL" ] && break
    done
    if [ -n "${AL:-}" ]; then
        CL=$(awk -v s="$AL" 'NR>=s{d+=gsub(/{/,"{");d-=gsub(/}/,"}")}NR>s&&d<=0{print NR;exit}' "$CONTRACTS")
        sed -i "${CL}i\\\\tcommon.BytesToAddress([]byte{0x20}): \&vecOpPrecompile{}, // VECOP" "$CONTRACTS"
        info "Registered VECOP"
    fi
fi
ok "Precompile ready"

# ── Step 2: Build geth ────────────────────────────────────────────
echo ""
echo -e "${B}── Step 2 : Build geth ──${N}"
cd "$GETH_DIR"
set +e
BUILD_OUT=$(CGO_ENABLED=1 go build -tags "$VECOP_GO_TAGS" -o build/bin/geth ./cmd/geth 2>&1)
BUILD_RC=$?
set -e
echo "$BUILD_OUT" | tail -3
if [ $BUILD_RC -ne 0 ]; then
    echo "$BUILD_OUT" | grep -E "error|undefined|cannot" | head -10
    die "geth build failed"
fi
ok "geth built"

# ── Step 3: Compile Solidity ──────────────────────────────────────
echo ""
echo -e "${B}── Step 3 : Compile Solidity ──${N}"
cd "$SCRIPT_DIR/solidity"
forge build --force 2>&1 | tail -3
ok "forge build"

# ── Step 4: Start geth ───────────────────────────────────────────
echo ""
echo -e "${B}── Step 4 : Start geth ──${N}"
GETH_BIN="$GETH_DIR/build/bin/geth"
GETH_DATA_DIR="$(mktemp -d /tmp/nvmpy-reshape-XXXXXX)"
"$GETH_BIN" --dev --dev.period=0 --dev.gaslimit 500000000 --rpc.gascap 0 \
    --http --http.port="$GETH_PORT" --http.api="eth,net,web3,personal" \
    --datadir="$GETH_DATA_DIR" --verbosity=1 2>"$GETH_DATA_DIR/geth.log" &
GETH_PID=$!
RPC="http://127.0.0.1:$GETH_PORT"
for i in $(seq 1 30); do cast block-number --rpc-url "$RPC" &>/dev/null && break; sleep 0.5; done
ACCOUNT=$(cast rpc --rpc-url "$RPC" eth_accounts | jq -r '.[0]')
for i in $(seq 1 5); do
    cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --to "$ACCOUNT" --value 0 --json &>/dev/null && break
    sleep 1
done
ok "geth ready"

# ── Step 5: Deploy ────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 5 : Deploy ──${N}"

deploy_forge() {
    local bc=$(forge inspect "$1" bytecode 2>/dev/null | tr -d '[:space:]')
    [ -z "$bc" ] && return 1
    set +e
    local out=""
    for _a in 1 2 3 4 5; do
        out=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --create "$bc" --json 2>&1)
        [ $? -eq 0 ] && break; sleep 2
    done
    set -e
    echo "$out" | python3 -c "
import sys,json
try: d=json.load(sys.stdin); print(d.get('contractAddress',''))
except: print('')
" 2>/dev/null | tr -d '[:space:]'
}

TESTS=$(deploy_forge NTT_Reshape_Tests) && ok "NTT_Reshape_Tests → $TESTS" || die "deploy failed"
sleep 1

# ── Step 6: Algebraic tests ──────────────────────────────────────
echo ""
echo -e "${B}── Step 6 : Algebraic property tests ──${N}"

run_test() {
    local r=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$TESTS" "${1}()" 2>&1) || true
    if echo "$r" | grep -qi "revert\|error"; then
        fail "$2" "$(echo "$r" | head -1 | cut -c1-80)"
    else ok "$2"; fi
}

run_test "testRoundtrip"   "Roundtrip: iNTT(NTT(a)) == a"
run_test "testZeroFwd"     "NTT(0) == 0"
run_test "testZeroInv"     "iNTT(0) == 0"
run_test "testLinearity"   "NTT(a+b) == NTT(a) + NTT(b)"
run_test "testRange"       "All outputs in [0, Q)"
run_test "testIdentity"    "a * [1,0..0] == a"
run_test "testConvolution" "(1+2x+3x²)(4+5x) = 4+13x+22x²+15x³"

# ── Step 7: Gas benchmarks ───────────────────────────────────────
echo ""
echo -e "${B}── Step 7 : Gas benchmarks ──${N}"

bench() {
    local raw=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$TESTS" "${1}()(uint256)" 2>&1 || true)
    python3 -c "v='${raw}'.split()[0].strip();print(int(v,16) if v.startswith('0x') else int(v))" 2>/dev/null || echo "err"
}

G_FWD=$(bench "gasNttForward")
G_INV=$(bench "gasNttInverse")

echo ""
printf "  %-20s %10s gas\n" "NTT forward" "$G_FWD"
printf "  %-20s %10s gas\n" "NTT inverse" "$G_INV"
if [ "$G_FWD" != "err" ] && [ "$G_INV" != "err" ] 2>/dev/null; then
    TOTAL=$((G_FWD + G_INV))
    printf "  %-20s %10s gas\n" "Roundtrip" "$TOTAL"
fi

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${N}"
echo -e "${B}  Results: $PASS passed, $FAIL failed${N}"
echo -e "${B}═══════════════════════════════════════════════════════${N}"
