#!/usr/bin/env bash
# =============================================================================
# rebuild_and_test.sh — Intègre VECOP dans geth, recompile, teste, benchmark
#
# Usage:  ./rebuild_and_test.sh [GETH_DIR]
#   GETH_DIR  default: ~/go-ethereum
#
# À lancer depuis la racine de NVMpy/
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/nvmpy_env.sh"
GETH_DIR="${1:-$HOME/go-ethereum}"
VMDIR="$GETH_DIR/core/vm"
OPCODE_DIR="$SCRIPT_DIR/opcode"
SOLIDITY_DIR="$SCRIPT_DIR/solidity"
GETH_PORT=8557
GETH_PID=""
GETH_DATA_DIR=""

RED='\033[0;31m'; GREEN='\033[0;32m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'
ok()   { echo -e "${GREEN}  OK${NC}  $*"; }
fail() { echo -e "${RED}FAIL${NC}  $*"; }
info() { echo -e "${CYAN}  ..${NC}  $*"; }
die()  { echo -e "${RED} ERR${NC}  $*"; exit 1; }

cleanup() {
    [ -n "$GETH_PID" ] && kill "$GETH_PID" 2>/dev/null; wait "$GETH_PID" 2>/dev/null || true
    [ -n "$GETH_DATA_DIR" ] && rm -rf "$GETH_DATA_DIR" 2>/dev/null || true
}
trap cleanup EXIT

for t in forge cast jq python3 curl; do command -v "$t" &>/dev/null || die "Missing: $t"; done

echo ""
echo -e "${BOLD}═══════════════════════════════════════════════════════${NC}"
echo -e "${BOLD}  NVMpy — Rebuild, Test & Benchmark${NC}"
echo -e "${BOLD}═══════════════════════════════════════════════════════${NC}"
echo ""

# ═════════════════════════════════════════════════════════════════
#  Step 1: Integrate precompile into geth
# ═════════════════════════════════════════════════════════════════
echo -e "${BOLD}── Step 1 : Integrate precompile ──${NC}"

[ -f "$VMDIR/evm.go" ] || die "Not a geth tree: $GETH_DIR"

cp "$SCRIPT_DIR/precompile/contracts_vecop.go"     "$VMDIR/"
cp "$SCRIPT_DIR/precompile/contracts_vecop_run.go"  "$VMDIR/"
cp "$SCRIPT_DIR/precompile/contracts_vecop_run_avx2.go" "$VMDIR/"
cp "$SCRIPT_DIR/precompile/vecop_gas_table.go" "$VMDIR/"
rm -f "$VMDIR/contracts_vecop_cgo.go"

# AVX2: install C kernel
if echo "$VECOP_GO_TAGS" | grep -q vecop_avx2; then
    rm -f "$VMDIR/precompile_fast.c" "$VMDIR/precompile_fast.h"
    cp "$SCRIPT_DIR/precompile/precompile_fast.c" "$VMDIR/vecop_avx2.c"
    cp "$SCRIPT_DIR/precompile/precompile_fast.h" "$VMDIR/vecop_avx2.h"
    cp "$SCRIPT_DIR/precompile/contracts_vecop_ckernel.go" "$VMDIR/"
    cp "$SCRIPT_DIR/precompile/tests/contracts_vecop_diff_test.go" "$VMDIR/"
    info "Copied precompile Go + C/AVX2 kernel files"
else
    rm -f "$VMDIR/precompile_fast.c" "$VMDIR/precompile_fast.h" "$VMDIR/vecop_avx2.c" "$VMDIR/vecop_avx2.h"
    rm -f "$VMDIR/contracts_vecop_ckernel.go" "$VMDIR/contracts_vecop_diff_test.go"
    info "Copied precompile Go files (pure Go mode)"
fi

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
        info "Registered precompile in $MAP"
    fi
else
    info "Precompile already registered"
fi

# Integrate opcode if available
if [ -f "$OPCODE_DIR/integrate_vecop.sh" ] && [ -f "$OPCODE_DIR/instructions_vecop.go" ]; then
    bash "$OPCODE_DIR/integrate_vecop.sh" "$GETH_DIR"
    info "Opcode 0x4c integrated"
fi

ok "Integration done"

# ═════════════════════════════════════════════════════════════════
#  Step 2: Go unit tests
# ═════════════════════════════════════════════════════════════════
echo ""
echo -e "${BOLD}── Step 2 : Go unit tests ──${NC}"

if [ -f "$SCRIPT_DIR/precompile/tests/contracts_vecop_test.go" ]; then
    cp "$SCRIPT_DIR/precompile/tests/contracts_vecop_test.go" "$VMDIR/"
    cp "$SCRIPT_DIR/precompile/tests/contracts_vecop_spec_test.go" "$VMDIR/"
    cp "$SCRIPT_DIR/precompile/tests/contracts_vecop_exec_test.go" "$VMDIR/"
    cd "$GETH_DIR"
    go test -tags "$VECOP_GO_TAGS" -run TestVecOp -count=1 ./core/vm/ 2>&1 | tail -5
    ok "Go tests passed"
else
    info "No test file — skipping"
fi

# ═════════════════════════════════════════════════════════════════
#  Step 3: Build geth
# ═════════════════════════════════════════════════════════════════
echo ""
echo -e "${BOLD}── Step 3 : Build geth ──${NC}"
cd "$GETH_DIR"
CGO_ENABLED=1 go build -tags "$VECOP_GO_TAGS" -o build/bin/geth ./cmd/geth 2>&1 | tail -3
GETH_BIN="$GETH_DIR/build/bin/geth"
[ -x "$GETH_BIN" ] || die "geth not built"
ok "geth built"

# ═════════════════════════════════════════════════════════════════
#  Step 4: Start geth dev node
# ═════════════════════════════════════════════════════════════════
echo ""
echo -e "${BOLD}── Step 4 : Start geth ──${NC}"
GETH_DATA_DIR="$(mktemp -d /tmp/nvmpy-bench-XXXXXX)"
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
ok "geth ready ($ACCOUNT)"

# ═════════════════════════════════════════════════════════════════
#  Step 5: Compile & Deploy
# ═════════════════════════════════════════════════════════════════
echo ""
echo -e "${BOLD}── Step 5 : Compile & deploy ──${NC}"
cd "$SOLIDITY_DIR"
forge build --force 2>&1 | tail -3
ok "forge build"
# ETHFALCON reference, own foundry project (ETHFALCON profile: optimizer_runs 1e6)
if (cd "$SOLIDITY_DIR/ethfalcon_ref" && forge build 2>&1 | tail -1); then
    ok "forge build ethfalcon_ref"
fi

deploy() {
    local bc=$(forge inspect "$1" bytecode 2>/dev/null | tr -d '[:space:]')
    [ -n "$bc" ] || { echo ""; return 1; }
    local out
    for _a in 1 2 3; do
        out=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked \
            --create "$bc" --json 2>&1) && break; sleep 2
    done
    echo "$out" | python3 -c "
import sys,json
try: d=json.load(sys.stdin); print(d.get('contractAddress') or '')
except: print('')" 2>/dev/null | tr -d '[:space:]'
}

PACKED=$(deploy FalconNTT_Packed)   && ok "FalconNTT_Packed  -> $PACKED" || die "deploy Packed"
BENCH=$(deploy VecOpBench)          && ok "VecOpBench        -> $BENCH"  || die "deploy Bench"
YUL=$(deploy FalconNTT_Yul 2>/dev/null) && ok "FalconNTT_Yul     -> $YUL" \
    || { YUL=""; info "FalconNTT_Yul not available"; }
HMUL=$(deploy FalconHalfMulBench)  && ok "FalconHalfMulBench -> $HMUL" || die "deploy FalconHalfMulBench"
REF8=$(cd "$SOLIDITY_DIR/ethfalcon_ref" && deploy Falcon8Ref) && ok "Falcon8Ref (ETHFALCON) -> $REF8" \
    || { REF8=""; info "Falcon8Ref not available"; }
sleep 1

# ═════════════════════════════════════════════════════════════════
#  Step 6: NTT correctness tests
# ═════════════════════════════════════════════════════════════════
echo ""
echo -e "${BOLD}── Step 6 : NTT correctness ──${NC}"

run_test() {
    local r=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$1" "${2}()" 2>&1) || true
    if echo "$r" | grep -qi "revert\|error\|Error"; then
        fail "$3: $(echo "$r" | head -1 | cut -c1-80)"
    else ok "$3"; fi
}

run_test "$PACKED" "testRoundtrip"       "Roundtrip"
run_test "$PACKED" "testZero"            "Zero"
run_test "$PACKED" "testLinearity"       "Linearity"
run_test "$PACKED" "testRange"           "Range"
run_test "$PACKED" "testPolyMulIdentity" "PolyMul identity"
run_test "$PACKED" "testConvolution"     "Convolution"

# ═════════════════════════════════════════════════════════════════
#  Step 7: Cross-compatibility with Yul reference
# ═════════════════════════════════════════════════════════════════
echo ""
echo -e "${BOLD}── Step 7 : Cross-compatibility ──${NC}"

# Packed (VECOP) against the pure Yul NTT. Same evaluations, different output
# order (bit-reversed for Yul, VECOP lane layout for Packed): the order is read
# on NTT(X) and checked on a second polynomial (scripts/ntt_crosscheck.py).
if [ -n "$YUL" ]; then
    POLY_ARGS=""; X_ARGS=""
    for i in $(seq 0 511); do
        POLY_ARGS="${POLY_ARGS}${POLY_ARGS:+,}$(( (i * 37 + 5) % 12289 ))"
        X_ARGS="${X_ARGS}${X_ARGS:+,}$(( i == 1 ? 1 : 0 ))"
    done
    ntt_call() {
        timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" \
            "$1" "$2(uint256[])(uint256[])" "[$3]" 2>/dev/null || echo "ERROR"
    }
    XCHK="$SCRIPT_DIR/scripts/ntt_crosscheck.py"
    FX_P=$(ntt_call "$PACKED" nttForward "$X_ARGS")
    FX_Y=$(ntt_call "$YUL"    nttFwdYul  "$X_ARGS")
    FA_P=$(ntt_call "$PACKED" nttForward "$POLY_ARGS")
    FA_Y=$(ntt_call "$YUL"    nttFwdYul  "$POLY_ARGS")
    if B_Y=$(python3 "$XCHK" fwd "$FX_P" "$FX_Y" "$FA_P" "$FA_Y" "$POLY_ARGS"); then
        ok "Forward: Packed == pure Yul (up to the output order)"
        INV_P=$(ntt_call "$PACKED" nttInverse "$POLY_ARGS")
        INV_Y=$(ntt_call "$YUL"    nttInvYul  "$B_Y")
        if python3 "$XCHK" eq "$INV_P" "$INV_Y"; then
            ok "Inverse: Packed == pure Yul"
        else fail "Inverse mismatch"; fi
    else fail "Forward mismatch"; fi
else info "Yul not deployed — skip"; fi

# NVMpy against the ETHFALCON SWAR reference on s1 = INTT(NTT(s2) o h): same
# compact s2 and key, same canonical compact s1 (two pseudo-random pairs).
if [ -n "$REF8" ]; then
    HM_OK=1
    for seed in 1 2; do
        read -r S2_ARGS H_ARGS < <(python3 -c "
import random
r = random.Random($seed)
c = lambda: ','.join(str(sum(r.randrange(12289) << (16 * j) for j in range(16))) for _ in range(32))
print(c(), c())")
        HM_N=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$HMUL" \
            "halfMul(uint256[],uint256[])(uint256[])" "[$S2_ARGS]" "[$H_ARGS]" 2>/dev/null || echo "ERROR")
        HM_R=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$REF8" \
            "halfMul(uint256[],uint256[])(uint256[])" "[$S2_ARGS]" "[$H_ARGS]" 2>/dev/null || echo "ERROR")
        { [ "$HM_N" != "ERROR" ] && [ "$HM_N" = "$HM_R" ]; } || HM_OK=0
    done
    if [ "$HM_OK" = 1 ]; then ok "s1 = INTT(NTT(s2)·h): NVMpy == ETHFALCON falcon8"
    else fail "s1 = INTT(NTT(s2)·h): NVMpy != ETHFALCON falcon8"; fi
else info "Falcon8Ref not deployed — skip"; fi

# ═════════════════════════════════════════════════════════════════
#  Step 8: Gas benchmarks — individual operations
# ═════════════════════════════════════════════════════════════════
echo ""
echo -e "${BOLD}── Step 8 : Gas benchmarks ──${NC}"
echo ""

bench() {
    [ -z "$1" ] && { echo ""; return; }
    local raw=$(timeout 30 cast call --rpc-url "$RPC" --from "$ACCOUNT" \
        "$1" "${2}()(uint256)" 2>&1 || true)
    python3 -c "
v='${raw}'.split()[0].strip()
try: print(int(v,16) if v.startswith('0x') else int(v))
except: print('')
" 2>/dev/null || echo ""
}

# Individual ops
G_ADD256=$(bench "$BENCH" "benchAdd256")
G_ADD512=$(bench "$BENCH" "benchAdd512")
G_SUB256=$(bench "$BENCH" "benchSub256")
G_SUB512=$(bench "$BENCH" "benchSub512")
G_MUL256=$(bench "$BENCH" "benchMul256")
G_MUL512=$(bench "$BENCH" "benchMul512")
G_DOT256=$(bench "$BENCH" "benchDot256")
G_PERM256=$(bench "$BENCH" "benchPermute256")
G_WHERE256=$(bench "$BENCH" "benchWhere256")
G_WHERE512=$(bench "$BENCH" "benchWhere512")
G_REP2=$(bench "$BENCH" "benchRepeat512K2")
G_REP64=$(bench "$BENCH" "benchRepeat512K64")

# NTT
G_NTT_FWD=$(bench "$PACKED" "gasNttForward")
G_NTT_INV=$(bench "$PACKED" "gasNttInverse")
G_HM_NVMPY=$(bench "$HMUL" "gasHalfMul")
G_HM_REF8=$(bench "${REF8:-}" "gasHalfMul")

echo -e "${BOLD}  ┌────────────────────────────────────┬──────────┐${NC}"
echo -e "${BOLD}  │  Operation                         │  Gas     │${NC}"
echo -e "${BOLD}  ├────────────────────────────────────┼──────────┤${NC}"
printf   "  │  ADD        N=256  mod=12289       │ %8s │\n" "${G_ADD256:-err}"
printf   "  │  ADD        N=512  mod=12289       │ %8s │\n" "${G_ADD512:-err}"
printf   "  │  SUB        N=256  mod=12289       │ %8s │\n" "${G_SUB256:-err}"
printf   "  │  SUB        N=512  mod=12289       │ %8s │\n" "${G_SUB512:-err}"
printf   "  │  MUL        N=256  mod=12289       │ %8s │\n" "${G_MUL256:-err}"
printf   "  │  MUL        N=512  mod=12289       │ %8s │\n" "${G_MUL512:-err}"
printf   "  │  DOT        N=256  mod=12289       │ %8s │\n" "${G_DOT256:-err}"
printf   "  │  PERMUTE    N=256                  │ %8s │\n" "${G_PERM256:-err}"
printf   "  │  WHERE      N=256  alternating     │ %8s │\n" "${G_WHERE256:-err}"
printf   "  │  WHERE      N=512  alternating     │ %8s │\n" "${G_WHERE512:-err}"
printf   "  │  REPEAT     N=512  K=2             │ %8s │\n" "${G_REP2:-err}"
printf   "  │  REPEAT     N=512  K=64            │ %8s │\n" "${G_REP64:-err}"
echo -e "${BOLD}  ├────────────────────────────────────┼──────────┤${NC}"
printf   "  │  NTT-512 Fwd  (Packed+VECOP)       │ %8s │\n" "${G_NTT_FWD:-err}"
printf   "  │  NTT-512 Inv  (Packed+VECOP)       │ %8s │\n" "${G_NTT_INV:-err}"
echo -e "${BOLD}  ├────────────────────────────────────┼──────────┤${NC}"
printf   "  │  s1 chain  NVMpy (VECOP)           │ %8s │\n" "${G_HM_NVMPY:-err}"
printf   "  │  s1 chain  ETHFALCON falcon8 SWAR  │ %8s │\n" "${G_HM_REF8:-n/a}"
echo -e "${BOLD}  └────────────────────────────────────┴──────────┘${NC}"
echo "  s1 chain = INTT(NTT(s2)·h) from compact s2 and h (ETHFALCON exp/pq-verifier-gas 012e080)"

if [ -n "$G_HM_REF8" ] && [ -n "$G_HM_NVMPY" ] && [ "$G_HM_NVMPY" -gt 0 ] 2>/dev/null; then
    RATIO=$(python3 -c "print(f'{int(${G_HM_REF8})/int(${G_HM_NVMPY}):.1f}')")
    echo ""
    echo -e "  ${GREEN}s1 chain: ETHFALCON falcon8 / NVMpy = ${RATIO}×${NC}"
fi

# ═════════════════════════════════════════════════════════════════
#  Step 9: Per-op cost analysis
# ═════════════════════════════════════════════════════════════════
echo ""
echo -e "${BOLD}── Step 9 : Per-op cost analysis ──${NC}"
echo ""

python3 -c "
import sys

ops = {
    'ADD N=256': '${G_ADD256:-}',
    'ADD N=512': '${G_ADD512:-}',
    'SUB N=256': '${G_SUB256:-}',
    'SUB N=512': '${G_SUB512:-}',
    'MUL N=256': '${G_MUL256:-}',
    'MUL N=512': '${G_MUL512:-}',
    'DOT N=256': '${G_DOT256:-}',
    'PERMUTE N=256': '${G_PERM256:-}',
    'WHERE N=256': '${G_WHERE256:-}',
    'WHERE N=512': '${G_WHERE512:-}',
    'REPEAT N=512 K=2': '${G_REP2:-}',
    'REPEAT N=512 K=64': '${G_REP64:-}',
}

print('  Per-element cost (gas / N):')
print()
for name, g in ops.items():
    try:
        gas = int(g)
        n = 512 if '512' in name else 256
        per_elem = gas / n if n > 0 else 0
        # Subtract ~100 for warm call overhead to get pure precompile cost
        precompile_only = gas - 100  # warm staticcall cost
        per_elem_pure = precompile_only / n
        print(f'    {name:25s}  {gas:6d} gas  ({per_elem:.1f}/elem, ~{precompile_only}/N precompile)')
    except:
        print(f'    {name:25s}  error')

fwd = int('${G_NTT_FWD:-0}' or '0')
inv = int('${G_NTT_INV:-0}' or '0')
if fwd > 0:
    print()
    print(f'  NTT-512 forward:  {fwd:6d} gas = {fwd/512:.1f}/coeff')
    print(f'  NTT-512 inverse:  {inv:6d} gas = {inv/512:.1f}/coeff')
    print(f'  NTT roundtrip:    {fwd+inv:6d} gas = {(fwd+inv)/512:.1f}/coeff')
hm = int('${G_HM_NVMPY:-0}' or '0')
r8 = int('${G_HM_REF8:-0}' or '0')
if hm > 0:
    print(f'  s1 chain NVMpy:   {hm:6d} gas = {hm/512:.1f}/coeff')
if r8 > 0:
    print(f'  s1 chain falcon8: {r8:6d} gas = {r8/512:.1f}/coeff (ETHFALCON SWAR)')
"

echo ""
echo -e "${BOLD}═══════════════════════════════════════════════════════${NC}"
echo -e "${BOLD}  Done.${NC}"
echo -e "${BOLD}═══════════════════════════════════════════════════════${NC}"
echo ""
