#!/usr/bin/env bash
# =============================================================================
# test_dilithium.sh — Build geth with VECOP, deploy Dilithium contracts,
#                     cross-check forward NTT hash vs Python reference,
#                     report gas benchmarks (pure Yul vs VECOP).
# Usage:  ./test_dilithium.sh [GETH_DIR]
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/nvmpy_env.sh"
GETH_DIR="${1:-$HOME/go-ethereum}"
VMDIR="$GETH_DIR/core/vm"
SOLIDITY_DIR="$SCRIPT_DIR/solidity"
GETH_PORT=8559
GETH_PID=""
GETH_DATA_DIR=""
PASS=0; FAIL=0

# Python-computed expected hash for nttForward(test_poly = (i*37+5) % q)
EXPECTED_HASH="0x6965470e32518cff543565403bf049459a06b5d61c65c7894689990b48e95d11"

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
echo -e "${B}  NVMpy — Dilithium NTT Test (precompile 0x20)${N}"
echo -e "${B}═══════════════════════════════════════════════════════${N}"

# ── Integrate precompile ─────────────────────────────────────────
echo ""
echo -e "${B}── Step 1 : Integrate precompile ──${N}"
bash "$SCRIPT_DIR/scripts/gen_default_gas.sh"
cp "$SCRIPT_DIR/precompile/contracts_vecop.go"    "$VMDIR/"
cp "$SCRIPT_DIR/precompile/contracts_vecop_run.go" "$VMDIR/"
cp "$SCRIPT_DIR/precompile/contracts_vecop_run_avx2.go" "$VMDIR/"
rm -f "$VMDIR/contracts_vecop_cgo.go"
cp "$SCRIPT_DIR/precompile/vecop_gas_table.go"           "$VMDIR/"
cp "$SCRIPT_DIR/shake/contracts_shake.go" "$VMDIR/" 2>/dev/null || true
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
rm -f "$VMDIR/instructions_vecop.go"
rm -f "$VMDIR/contracts_vecop_cbench_test.go"
cd "$GETH_DIR"
git checkout core/vm/gas_table.go 2>/dev/null || true
git checkout core/vm/jump_table.go 2>/dev/null || true
git checkout core/vm/opcodes.go 2>/dev/null || true
git checkout params/protocol_params.go 2>/dev/null || true

if echo "$VECOP_GO_TAGS" | grep -q vecop_avx2; then
    cp "$SCRIPT_DIR/precompile/precompile_fast.c" "$VMDIR/vecop_avx2.c"
    cp "$SCRIPT_DIR/precompile/precompile_fast.h" "$VMDIR/vecop_avx2.h"
    cp "$SCRIPT_DIR/precompile/contracts_vecop_ckernel.go" "$VMDIR/"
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
GETH_DATA_DIR="$(mktemp -d /tmp/nvmpy-dil-XXXXXX)"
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
PACKED=$(deploy DilithiumNTT_Packed) && ok "DilithiumNTT_Packed → $PACKED" || die "deploy DilithiumNTT_Packed"
YUL=$(deploy DilithiumNTT_Yul 2>/dev/null) && ok "DilithiumNTT_Yul    → $YUL" || YUL=""
sleep 1

# ── Cross-check tests ────────────────────────────────────────────
echo ""
# ── Coefficient-wise comparison VECOP vs Yul ─────────────────────
echo ""
echo -e "${B}── Step 5b : VECOP vs Yul coefficient-wise comparison ──${N}"
CMP_BC=$(forge inspect CompareVecopYul bytecode 2>/dev/null | tr -d '[:space:]')
if [ -n "$CMP_BC" ]; then
    CMP_OUT=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --create "$CMP_BC" --json 2>&1) || CMP_OUT=""
    CMP=$(echo "$CMP_OUT" | python3 -c "import sys,json;d=json.load(sys.stdin);print(d.get('contractAddress',''))" 2>/dev/null | tr -d '[:space:]')
    if [ -n "$CMP" ]; then
        ok "CompareVecopYul    → $CMP"
        # Test 1: forwardsMatch on _testPoly
        R=$(timeout 60 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$CMP" "forwardsMatch()(bool,uint256,uint256,uint256)" 2>&1 || true)
        FIRST=$(echo "$R" | head -1 | tr -d '[:space:]')
        if [ "$FIRST" = "true" ]; then
            ok "VECOP forward == Yul forward (256 coefficients on _testPoly)"
        else
            FIRST_POS=$(echo "$R"  | sed -n '2p')
            YUL_VAL=$(echo "$R"    | sed -n '3p')
            VECOP_VAL=$(echo "$R"  | sed -n '4p')
            fail "VECOP forward != Yul forward"
            echo "        first divergence at index $FIRST_POS:"
            echo "          Yul   = $YUL_VAL"
            echo "          VECOP = $VECOP_VAL"
        fi
        # Test 2: same on delta input  
        R=$(timeout 60 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$CMP" "forwardsMatchDelta()(bool,uint256,uint256,uint256)" 2>&1 || true)
        FIRST=$(echo "$R" | head -1 | tr -d '[:space:]')
        if [ "$FIRST" = "true" ]; then
            ok "VECOP forward == Yul forward (on Dirac delta)"
        else
            FIRST_POS=$(echo "$R"  | sed -n '2p')
            YUL_VAL=$(echo "$R"    | sed -n '3p')
            VECOP_VAL=$(echo "$R"  | sed -n '4p')
            fail "VECOP forward != Yul forward (delta)"
            echo "        first divergence at index $FIRST_POS:"
            echo "          Yul   = $YUL_VAL"
            echo "          VECOP = $VECOP_VAL"
        fi
    else
        fail "CompareVecopYul deploy failed"
    fi
else
    info "CompareVecopYul.sol not found in solidity/src — skipping"
fi

echo -e "${B}── Step 5 : Cross-check vs Python reference ──${N}"

# 1) VECOP forward hash vs Python reference
HASH_VECOP=$(timeout 60 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$PACKED" "nttForwardHash()(bytes32)" 2>&1 | tr -d '[:space:]')
if [ "$HASH_VECOP" = "$EXPECTED_HASH" ]; then
    ok "VECOP forward hash == Python reference"
    info "  hash: $HASH_VECOP"
else
    fail "VECOP forward hash mismatch"
    echo "        Expected: $EXPECTED_HASH"
    echo "        Got:      $HASH_VECOP"
fi

# 2) Yul forward hash (sanity: Yul should match too since it's the textbook NTT)
if [ -n "$YUL" ]; then
    HASH_YUL=$(timeout 60 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$YUL" "nttForwardHash()(bytes32)" 2>&1 | tr -d '[:space:]')
    if [ "$HASH_YUL" = "$EXPECTED_HASH" ]; then
        ok "Yul   forward hash == Python reference"
    else
        fail "Yul forward hash mismatch"
        echo "        Expected: $EXPECTED_HASH"
        echo "        Got:      $HASH_YUL"
    fi
    # 3) Cross-check Yul vs VECOP
    if [ "$HASH_YUL" = "$HASH_VECOP" ]; then
        ok "Yul forward hash == VECOP forward hash"
    else
        fail "Yul vs VECOP forward hash differ"
    fi
fi

# ── Single VECOP call isolation tests ────────────────────────────
echo ""
echo -e "${B}── Step 5c : Isolated VECOP call tests ──${N}"
SINGLE_BC=$(forge inspect SingleVecopCall bytecode 2>/dev/null | tr -d '[:space:]')
if [ -n "$SINGLE_BC" ]; then
    SINGLE_OUT=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --create "$SINGLE_BC" --json 2>&1) || SINGLE_OUT=""
    SINGLE=$(echo "$SINGLE_OUT" | python3 -c "import sys,json;d=json.load(sys.stdin);print(d.get('contractAddress',''))" 2>/dev/null | tr -d '[:space:]')
    if [ -n "$SINGLE" ]; then
        ok "SingleVecopCall    → $SINGLE"
        # Test N=128
        R=$(timeout 60 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$SINGLE" "callAdd_N128_inBit7()(uint256,uint256,uint256)" 2>&1 || true)
        F0=$(echo "$R" | head -1 | awk '{print $1}')
        F1=$(echo "$R" | sed -n '2p'    | awk '{print $1}')
        RS=$(echo "$R" | sed -n '3p'    | awk '{print $1}')
        if [ "$F0" = "130" ] && [ "$F1" = "132" ]; then
            ok "VECOP ADD N=128 inBit=7  → [130,132,...] retSize=$RS"
        else
            fail "VECOP ADD N=128 inBit=7 returned [$F0,$F1] (expected [130,132]) retSize=$RS"
        fi
        # Test N=256
        R=$(timeout 60 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$SINGLE" "callAdd_N256_inBit8()(uint256,uint256,uint256)" 2>&1 || true)
        F0=$(echo "$R" | head -1 | awk '{print $1}')
        F1=$(echo "$R" | sed -n '2p'    | awk '{print $1}')
        RS=$(echo "$R" | sed -n '3p'    | awk '{print $1}')
        if [ "$F0" = "258" ] && [ "$F1" = "260" ]; then
            ok "VECOP ADD N=256 inBit=8  → [258,260,...] retSize=$RS"
        else
            fail "VECOP ADD N=256 inBit=8 returned [$F0,$F1] (expected [258,260]) retSize=$RS"
        fi
    else
        info "SingleVecopCall deploy failed (raw: $SINGLE_OUT)"
    fi
else
    info "SingleVecopCall.sol not found in solidity/src/ — skipping"
fi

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
[ -n "$YUL" ] && Y_FWD=$(bench "$YUL" "gasNttForward") && Y_INV=$(bench "$YUL" "gasNttInverse")

echo ""
printf "  %-20s %12s %12s %10s\n" "" "Pure Yul" "Precompile" "Speedup"
SPEEDUP_F="n/a"
SPEEDUP_I="n/a"
if [ -n "$Y_FWD" ] && [ -n "$P_FWD" ] && [ "$P_FWD" != "0" ]; then
    SPEEDUP_F=$(python3 -c "print(f'{$Y_FWD/$P_FWD:.2f}x')" 2>/dev/null || echo "n/a")
fi
if [ -n "$Y_INV" ] && [ -n "$P_INV" ] && [ "$P_INV" != "0" ]; then
    SPEEDUP_I=$(python3 -c "print(f'{$Y_INV/$P_INV:.2f}x')" 2>/dev/null || echo "n/a")
fi
printf "  %-20s %12s %12s %10s\n" "NTT forward" "${Y_FWD:-n/a}" "${P_FWD:-err}" "$SPEEDUP_F"
printf "  %-20s %12s %12s %10s\n" "NTT inverse" "${Y_INV:-n/a}" "${P_INV:-err}" "$SPEEDUP_I"

echo ""
echo -e "${B}  Results: $PASS passed, $FAIL failed${N}"
echo ""
[ "$FAIL" -gt 0 ] && exit 1 || true
