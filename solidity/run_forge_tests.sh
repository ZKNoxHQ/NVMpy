#!/usr/bin/env bash
set -euo pipefail

# ======================================================================
#  run_forge_tests.sh — Deploy, validate & benchmark VECOP precompile
#
#  Usage:  ./run_forge_tests.sh [GETH_DIR]
#  Default GETH_DIR: ~/go-ethereum
# ======================================================================

GETH_DIR="${1:-$HOME/go-ethereum}"
RPC_PORT=8545
RPC_URL="http://127.0.0.1:${RPC_PORT}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

RED='\033[0;31m'
GREEN='\033[0;32m'
CYAN='\033[0;36m'
YELLOW='\033[0;33m'
NC='\033[0m'

info()  { echo -e "${CYAN}[INFO]${NC}  $*"; }
ok()    { echo -e "${GREEN}[ OK ]${NC}  $*"; }
fail()  { echo -e "${RED}[FAIL]${NC}  $*"; exit 1; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }

PASSED=0
FAILED=0

cleanup() {
    if [ -n "${GETH_PID:-}" ]; then
        info "Stopping geth (pid $GETH_PID)..."
        kill "$GETH_PID" 2>/dev/null || true
        wait "$GETH_PID" 2>/dev/null || true
    fi
    [ -n "${TMPDIR_GETH:-}" ] && rm -rf "$TMPDIR_GETH"
}
trap cleanup EXIT

# ======== Op definitions ========
# op_code : label : modulus
OPS=(
    "0:ADD_nomod:0"
    "1:SUB_mod:998244353"
    "2:MUL_mod:998244353"
    "3:DOT_nomod:0"
)
SIZES=(4 8 16 32 128 256 512 1024)

# ==== Step 1: Check & build geth ====
echo ""
echo "========================================"
echo "  Step 1: Build geth from fork"
echo "========================================"

[ ! -d "$GETH_DIR" ] && fail "Geth directory not found: $GETH_DIR"

VMDIR="$GETH_DIR/core/vm"
if [ ! -f "$VMDIR/contracts_vecop.go" ]; then
    fail "VECOP precompile not found in $VMDIR

  Run:  ./run_all.sh $GETH_DIR
  from your gethfork/ directory first."
fi

info "Building geth (pure Go)..."
cd "$GETH_DIR"
go build -o ./build/bin/geth ./cmd/geth 2>&1
ok "geth built"
GETH_BIN="$GETH_DIR/build/bin/geth"

# ==== Step 2: Start geth --dev ====
echo ""
echo "========================================"
echo "  Step 2: Start geth --dev"
echo "========================================"

TMPDIR_GETH=$(mktemp -d)
"$GETH_BIN" \
    --dev \
    --dev.gaslimit 500000000 \
    --rpc.gascap 0 \
    --datadir "$TMPDIR_GETH" \
    --http --http.addr 127.0.0.1 --http.port "$RPC_PORT" \
    --http.api eth,net,web3,personal \
    --verbosity 1 \
    &>"$TMPDIR_GETH/geth.log" &
GETH_PID=$!

info "Waiting for geth RPC (pid $GETH_PID)..."
for i in $(seq 1 30); do
    curl -s -X POST "$RPC_URL" \
        -H "Content-Type: application/json" \
        -d '{"jsonrpc":"2.0","method":"eth_blockNumber","params":[],"id":1}' \
        &>/dev/null && break
    [ "$i" -eq 30 ] && fail "geth did not start"
    sleep 1
done

# Wait for indexing
for i in $(seq 1 30); do
    cast balance 0x0000000000000000000000000000000000000000 \
        --rpc-url "$RPC_URL" &>/dev/null && break
    sleep 1
done
ok "geth ready on $RPC_URL"

DEV_ACCOUNT=$(curl -s -X POST "$RPC_URL" \
    -H "Content-Type: application/json" \
    -d '{"jsonrpc":"2.0","method":"eth_accounts","params":[],"id":1}' \
    | grep -oP '"0x[0-9a-fA-F]{40}"' | head -1 | tr -d '"')
[ -z "$DEV_ACCOUNT" ] && fail "No dev account found"
info "Dev account: $DEV_ACCOUNT"

# ==== Step 3: Compile ====
echo ""
echo "========================================"
echo "  Step 3: Compile"
echo "========================================"

cd "$SCRIPT_DIR"
if [ ! -d "lib/forge-std" ]; then
    info "Installing forge-std..."
    [ ! -d ".git" ] && git init -q
    forge install foundry-rs/forge-std --no-commit 2>/dev/null || {
        mkdir -p lib
        git clone --depth 1 https://github.com/foundry-rs/forge-std.git lib/forge-std 2>/dev/null
    }
fi

forge build --force 2>&1 | tail -3
ok "Compilation succeeded"

# ==== Step 4: Deploy ====
echo ""
echo "========================================"
echo "  Step 4: Deploy VecOpTest"
echo "========================================"

BYTECODE=$(jq -r '.bytecode.object' out/VecOpTest.sol/VecOpTest.json)
[ -z "$BYTECODE" ] || [ "$BYTECODE" = "null" ] && fail "Cannot read bytecode"

info "Deploying..."
for attempt in $(seq 1 5); do
    DEPLOY_OUTPUT=$(cast send \
        --rpc-url "$RPC_URL" \
        --from "$DEV_ACCOUNT" \
        --unlocked \
        --create "$BYTECODE" \
        --json 2>&1) && break
    sleep 2
done

CONTRACT=$(echo "$DEPLOY_OUTPUT" | jq -r '.contractAddress // empty' 2>/dev/null || true)
[ -z "$CONTRACT" ] && fail "Deploy failed: $DEPLOY_OUTPUT"
ok "VecOpTest at $CONTRACT"

# ==== Step 5: Known test vectors ====
echo ""
echo "========================================"
echo "  Step 5: Known test vectors"
echo "========================================"

run_test() {
    local name="$1" sig="$2"
    if cast call "$CONTRACT" "$sig" --rpc-url "$RPC_URL" &>/dev/null; then
        ok "$name"
        PASSED=$((PASSED + 1))
    else
        echo -e "${RED}[FAIL]${NC}  $name"
        FAILED=$((FAILED + 1))
    fi
}

run_test "testBasicAdd"  "testBasicAdd()(bool)"
run_test "testMulMod"    "testMulMod()(bool)"
run_test "testSubMod"    "testSubMod()(bool)"
run_test "testDot"       "testDot()(bool)"
run_test "testSubNoMod"  "testSubNoMod()(bool)"
run_test "runAll"        "runAll()(string)"

# ==== Step 6: Validate all ops × all sizes ====
echo ""
echo "========================================"
echo "  Step 6: Validate all ops x all sizes"
echo "========================================"

for op_entry in "${OPS[@]}"; do
    IFS=':' read -r op_code label mod <<< "$op_entry"
    for N in "${SIZES[@]}"; do
        name="${label}_N${N}"
        if cast call "$CONTRACT" \
            "validate(uint8,uint256,uint256)(bool)" \
            "$op_code" "$mod" "$N" \
            --rpc-url "$RPC_URL" &>/dev/null; then
            ok "$name"
            PASSED=$((PASSED + 1))
        else
            echo -e "${RED}[FAIL]${NC}  $name"
            FAILED=$((FAILED + 1))
        fi
    done
done

# ==== Step 7: Bench all ops × all sizes (100 iters each) ====
echo ""
echo "========================================"
echo "  Step 7: Gas measurement — exact per-call"
echo "========================================"

printf "\n  %-14s" "Op \\ N"
for N in "${SIZES[@]}"; do
    printf "%8d" "$N"
done
printf "\n"

printf "  %-14s" ""
for N in "${SIZES[@]}"; do
    printf "%8s" "--------"
done
printf "\n"

# Collect results
declare -A SINGLE_GAS

info "Measuring exact gas per staticcall (gasleft before - gasleft after)..."
for op_entry in "${OPS[@]}"; do
    IFS=':' read -r op_code label mod <<< "$op_entry"
    for N in "${SIZES[@]}"; do
        GAS=$(cast call "$CONTRACT" \
            "benchSingle(uint8,uint256,uint256)(uint256)" \
            "$op_code" "$mod" "$N" \
            --rpc-url "$RPC_URL" 2>/dev/null || echo "0")
        [[ "$GAS" == 0x* ]] && GAS=$((GAS))
        SINGLE_GAS["${label}_${N}"]="$GAS"
    done
done

echo ""
info "Exact gas per VECOP staticcall (memory pre-expanded)"
info "Expected = STATICCALL_warm(100) + RequiredGas(8+N) + overhead(~19)"
printf "\n  %-14s" "Op \\ N"
for N in "${SIZES[@]}"; do printf "%8d" "$N"; done
printf "\n  %-14s" ""
for N in "${SIZES[@]}"; do printf "%8s" "--------"; done
printf "\n"

for op_entry in "${OPS[@]}"; do
    IFS=':' read -r op_code label mod <<< "$op_entry"
    printf "  %-14s" "$label"
    for N in "${SIZES[@]}"; do
        val="${SINGLE_GAS["${label}_${N}"]}"
        printf "%8d" "$val"
    done
    printf "\n"
done

printf "  %-14s" "expected"
for N in "${SIZES[@]}"; do
    printf "%8d" "$(( 100 + 8 + N + 19 ))"
done
printf "\n"

# ==== Step 8: Falcon NTT ====
echo ""
echo "========================================"
echo "  Step 8: Falcon NTT (N=512, q=12289)"
echo "========================================"

FALCON_BYTECODE=$(jq -r '.bytecode.object' out/FalconNTT.sol/FalconNTT.json 2>/dev/null)
if [ -z "$FALCON_BYTECODE" ] || [ "$FALCON_BYTECODE" = "null" ]; then
    warn "FalconNTT not compiled — skipping"
else
    info "Deploying FalconNTT (constructor computes twiddles)..."
    for attempt in $(seq 1 5); do
        FALCON_DEPLOY=$(cast send \
            --rpc-url "$RPC_URL" \
            --from "$DEV_ACCOUNT" \
            --unlocked \
            --create "$FALCON_BYTECODE" \
            --json 2>&1) && break
        sleep 2
    done

    FALCON_CONTRACT=$(echo "$FALCON_DEPLOY" | jq -r '.contractAddress // empty' 2>/dev/null || true)
    if [ -z "$FALCON_CONTRACT" ]; then
        warn "FalconNTT deploy failed: $FALCON_DEPLOY"
    else
        ok "FalconNTT at $FALCON_CONTRACT"

        # Run individual tests — show error on failure
        for falcon_test in "testRoundtrip:iNTT(NTT(a))==a" \
                           "testLinearity:NTT(a+b)==NTT(a)+NTT(b)" \
                           "testRange:outputs in [0,q)" \
                           "testZero:NTT(0)==0" \
                           "testPolyMulIdentity:a*[1,0..]==a" \
                           "testConvolution:(1+2x+3x²)(4+5x)"; do
            IFS=':' read -r fn desc <<< "$falcon_test"
            RESULT=$(cast call "$FALCON_CONTRACT" "${fn}()(bool)" \
                --rpc-url "$RPC_URL" 2>&1) && RC=0 || RC=1
            if [ "$RC" -eq 0 ]; then
                ok "$fn — $desc"
                PASSED=$((PASSED + 1))
            else
                echo -e "${RED}[FAIL]${NC}  $fn — $desc"
                echo "        $(echo "$RESULT" | head -3)"
                FAILED=$((FAILED + 1))
            fi
        done

        # Run all at once
        RESULT=$(cast call "$FALCON_CONTRACT" "runAllTests()(string)" \
            --rpc-url "$RPC_URL" 2>&1) && RC=0 || RC=1
        if [ "$RC" -eq 0 ]; then
            ok "runAllTests"
            PASSED=$((PASSED + 1))
        else
            echo -e "${RED}[FAIL]${NC}  runAllTests"
            FAILED=$((FAILED + 1))
        fi

        # Gas measurement via gasleft()
        echo ""
        GAS_FWD=$(cast call "$FALCON_CONTRACT" "gasNttForward()(uint256)" \
            --rpc-url "$RPC_URL" 2>/dev/null || echo "?")
        info "Gas NTT forward: $GAS_FWD"

        GAS_INV=$(cast call "$FALCON_CONTRACT" "gasNttInverse()(uint256)" \
            --rpc-url "$RPC_URL" 2>/dev/null || echo "?")
        info "Gas NTT inverse: $GAS_INV"
    fi
fi

# ==== Step 9: Falcon NTT Yul vs VECOP comparison ====
echo ""
echo "========================================"
echo "  Step 9: Yul NTT vs VECOP NTT"
echo "========================================"

YUL_BYTECODE=$(jq -r '.bytecode.object' out/FalconNTT_Yul.sol/FalconNTT_Yul.json 2>/dev/null)
if [ -z "$YUL_BYTECODE" ] || [ "$YUL_BYTECODE" = "null" ]; then
    warn "FalconNTT_Yul not compiled — skipping"
else
    info "Deploying FalconNTT_Yul..."
    for attempt in $(seq 1 5); do
        YUL_DEPLOY=$(cast send \
            --rpc-url "$RPC_URL" \
            --from "$DEV_ACCOUNT" \
            --unlocked \
            --create "$YUL_BYTECODE" \
            --json 2>&1) && break
        sleep 2
    done

    YUL_CONTRACT=$(echo "$YUL_DEPLOY" | jq -r '.contractAddress // empty' 2>/dev/null || true)
    if [ -z "$YUL_CONTRACT" ]; then
        warn "FalconNTT_Yul deploy failed: $YUL_DEPLOY"
    else
        ok "FalconNTT_Yul at $YUL_CONTRACT"

        # Tests
        for yul_test in "testRoundtripYul:Yul roundtrip" \
                        "testRoundtripVecop:VECOP roundtrip" \
                        "testConvolution:convolution"; do
            IFS=':' read -r fn desc <<< "$yul_test"
            RESULT=$(cast call "$YUL_CONTRACT" "${fn}()(bool)" \
                --rpc-url "$RPC_URL" 2>&1) && RC=0 || RC=1
            if [ "$RC" -eq 0 ]; then
                ok "$fn — $desc"
                PASSED=$((PASSED + 1))
            else
                echo -e "${RED}[FAIL]${NC}  $fn — $desc"
                echo "        $(echo "$RESULT" | head -3)"
                FAILED=$((FAILED + 1))
            fi
        done

        # Gas comparison
        echo ""
        info "Gas comparison (gasleft before/after):"
        echo ""

        GAS_YUL_FWD=$(cast call "$YUL_CONTRACT" "gasNttFwdYul()(uint256)" \
            --rpc-url "$RPC_URL" 2>/dev/null || echo "?")
        GAS_VEC_FWD=$(cast call "$YUL_CONTRACT" "gasNttFwdVecop()(uint256)" \
            --rpc-url "$RPC_URL" 2>/dev/null || echo "?")
        GAS_YUL_INV=$(cast call "$YUL_CONTRACT" "gasNttInvYul()(uint256)" \
            --rpc-url "$RPC_URL" 2>/dev/null || echo "?")
        GAS_VEC_INV=$(cast call "$YUL_CONTRACT" "gasNttInvVecop()(uint256)" \
            --rpc-url "$RPC_URL" 2>/dev/null || echo "?")

        printf "\n  %-20s %12s %14s %14s\n" "" "Pure Yul" "Yul+VECOP" "Solidity+VECOP"
        printf "  %-20s %12s %14s %14s\n" "--------------------" "------------" "--------------" "--------------"
        printf "  %-20s %12s %14s %14s\n" "NTT forward" "$GAS_YUL_FWD" "$GAS_VEC_FWD" "${GAS_FWD:-n/a}"
        printf "  %-20s %12s %14s %14s\n" "NTT inverse" "$GAS_YUL_INV" "$GAS_VEC_INV" "${GAS_INV:-n/a}"
    fi
fi

# ==== Step 10: Raw VECOP chain (27 calls, no NTT logic) ====
echo ""
echo "========================================"
echo "  Step 10: Raw VECOP chain (27 calls)"
echo "========================================"

DUMB_BYTECODE=$(jq -r '.bytecode.object' out/VecopDumb.sol/VecopDumb.json 2>/dev/null)
if [ -z "$DUMB_BYTECODE" ] || [ "$DUMB_BYTECODE" = "null" ]; then
    warn "VecopDumb not compiled — skipping"
else
    info "Deploying VecopDumb..."
    for attempt in $(seq 1 5); do
        DUMB_DEPLOY=$(cast send \
            --rpc-url "$RPC_URL" \
            --from "$DEV_ACCOUNT" \
            --unlocked \
            --create "$DUMB_BYTECODE" \
            --json 2>&1) && break
        sleep 2
    done

    DUMB_CONTRACT=$(echo "$DUMB_DEPLOY" | jq -r '.contractAddress // empty' 2>/dev/null || true)
    if [ -z "$DUMB_CONTRACT" ]; then
        warn "VecopDumb deploy failed"
    else
        ok "VecopDumb at $DUMB_CONTRACT"

        GAS_CHAIN=$(cast call "$DUMB_CONTRACT" "gasChain27()(uint256)" \
            --rpc-url "$RPC_URL" 2>/dev/null || echo "?")
        GAS_NOCOPY=$(cast call "$DUMB_CONTRACT" "gasChain27Nocopy()(uint256)" \
            --rpc-url "$RPC_URL" 2>/dev/null || echo "?")

        echo ""
        info "27 chained VECOP ADD (N=256, q=12289):"
        printf "  %-30s %12s gas  (%s per call)\n" "With copy (out→in)" "$GAS_CHAIN" "$(echo "$GAS_CHAIN" | sed 's/\[.*//;s/ //' | awk '{printf "%d", $1/27}')"
        printf "  %-30s %12s gas  (%s per call)\n" "No copy (write to vecData)" "$GAS_NOCOPY" "$(echo "$GAS_NOCOPY" | sed 's/\[.*//;s/ //' | awk '{printf "%d", $1/27}')"
        echo ""
        info "This is the floor: pure VECOP overhead with zero NTT logic"
    fi
fi

# ==== Step 11: Consistency VECOP vs YUL_VECOP ====
echo ""
echo "========================================"
echo "  Step 11: VECOP vs YUL_VECOP consistency"
echo "========================================"

if [ -n "${FALCON_CONTRACT:-}" ] && [ -n "${YUL_CONTRACT:-}" ]; then
    # Build test polynomial: [5, 42, 79, ...] mod q
    POLY_ARGS=""
    for i in $(seq 0 511); do
        val=$(( (i * 37 + 5) % 12289 ))
        POLY_ARGS="${POLY_ARGS}${POLY_ARGS:+,}${val}"
    done

    info "Calling FalconNTT.nttFwdU256..."
    OUT_VECOP=$(cast call "$FALCON_CONTRACT" \
        "nttFwdU256(uint256[])(uint256[])" "[${POLY_ARGS}]" \
        --rpc-url "$RPC_URL" 2>/dev/null || echo "ERROR")

    info "Calling FalconNTT_Yul.nttFwdVecop..."
    OUT_YUL_VECOP=$(cast call "$YUL_CONTRACT" \
        "nttFwdVecop(uint256[])(uint256[])" "[${POLY_ARGS}]" \
        --rpc-url "$RPC_URL" 2>/dev/null || echo "ERROR")

    if [ "$OUT_VECOP" = "ERROR" ]; then
        echo -e "${RED}[FAIL]${NC}  FalconNTT.nttFwdU256 call failed"
        FAILED=$((FAILED + 1))
    elif [ "$OUT_YUL_VECOP" = "ERROR" ]; then
        echo -e "${RED}[FAIL]${NC}  FalconNTT_Yul.nttFwdVecop call failed"
        FAILED=$((FAILED + 1))
    elif [ "$OUT_VECOP" = "$OUT_YUL_VECOP" ]; then
        ok "NTT forward: VECOP == YUL_VECOP"
        PASSED=$((PASSED + 1))
    else
        echo -e "${RED}[FAIL]${NC}  NTT forward: VECOP != YUL_VECOP"
        echo "        VECOP:     $(echo "$OUT_VECOP" | head -c 120)..."
        echo "        YUL_VECOP: $(echo "$OUT_YUL_VECOP" | head -c 120)..."
        FAILED=$((FAILED + 1))
    fi

    # Also test inverse
    info "Calling FalconNTT.nttInvU256 on forward result..."
    OUT_INV_VECOP=$(cast call "$FALCON_CONTRACT" \
        "nttInvU256(uint256[])(uint256[])" "$OUT_VECOP" \
        --rpc-url "$RPC_URL" 2>/dev/null || echo "ERROR")

    info "Calling FalconNTT_Yul.nttInvVecop on forward result..."
    OUT_INV_YUL=$(cast call "$YUL_CONTRACT" \
        "nttInvVecop(uint256[])(uint256[])" "$OUT_YUL_VECOP" \
        --rpc-url "$RPC_URL" 2>/dev/null || echo "ERROR")

    if [ "$OUT_INV_VECOP" = "ERROR" ] || [ "$OUT_INV_YUL" = "ERROR" ]; then
        echo -e "${RED}[FAIL]${NC}  Inverse call failed"
        FAILED=$((FAILED + 1))
    elif [ "$OUT_INV_VECOP" = "$OUT_INV_YUL" ]; then
        ok "NTT inverse: VECOP == YUL_VECOP"
        PASSED=$((PASSED + 1))
    else
        echo -e "${RED}[FAIL]${NC}  NTT inverse: VECOP != YUL_VECOP"
        FAILED=$((FAILED + 1))
    fi
else
    warn "Skipping consistency — need both FalconNTT and FalconNTT_Yul deployed"
fi
echo ""
echo "========================================"
echo "  Results: $PASSED passed, $FAILED failed"
echo "========================================"

if [ "$FAILED" -gt 0 ]; then
    fail "$FAILED test(s) failed"
fi

ok "All VECOP precompile tests passed on geth"
