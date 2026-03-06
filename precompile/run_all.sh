#!/usr/bin/env bash
set -euo pipefail

# ======================================================================
# run_all.sh -- Full pipeline: fork, bench both impls, calibrate, patch.
#
# Usage:
#   ./run_all.sh ~/go-ethereum
#
# No flags needed. Benchmarks both PureGo and AVX2 kernels.
# ======================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
GETH_DIR="${1:-${GETH_DIR:-$HOME/go-ethereum}}"
VMDIR="$GETH_DIR/core/vm"
CONTRACTS="$VMDIR/contracts.go"
BENCHTIME="${BENCHTIME:-2s}"
COUNT="${COUNT:-3}"

VECOP_ADDR="0x20"
VECOP_ENTRY='	common.BytesToAddress([]byte{0x20}): &vecOpPrecompile{}, // VECOP precompile'

CYAN='\033[0;36m'; GREEN='\033[0;32m'; RED='\033[0;31m'
YELLOW='\033[0;33m'; BOLD='\033[1m'; NC='\033[0m'
info()  { echo -e "${CYAN}[INFO]${NC}  $*"; }
ok()    { echo -e "${GREEN}[ OK ]${NC}  $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
fail()  { echo -e "${RED}[FAIL]${NC}  $*"; exit 1; }
step()  { echo ""; echo -e "${BOLD}========== $1 ==========${NC}"; echo ""; }

echo -e "${BOLD}"
echo "======================================================"
echo "  VECOP -- Full Pipeline (PureGo + AVX2)"
echo "======================================================"
echo -e "${NC}"
echo "  geth:      $GETH_DIR"
echo "  benchtime: $BENCHTIME"
echo "  count:     $COUNT"
echo ""

# --- Prerequisites ---
command -v go      &>/dev/null || fail "Go not found"
command -v gcc     &>/dev/null || fail "GCC not found"
command -v python3 &>/dev/null || fail "python3 not found"
[ -f "$CONTRACTS" ] || fail "geth not found at $GETH_DIR"

# ======================================================================
# Step 0: Clean previous run
# ======================================================================
if grep -q 'vecOpPrecompile' "$CONTRACTS" 2>/dev/null; then
    step "Step 0/7: Cleaning previous fork"
    rm -f "$VMDIR/contracts_vecop.go"
    rm -f "$VMDIR/contracts_vecop_run.go"
    rm -f "$VMDIR/contracts_vecop_cgo.go"
    rm -f "$VMDIR/contracts_vecop_test.go"
    rm -f "$VMDIR/precompile_vecop.c.inc"
    rm -f "$VMDIR/precompile_vecop.h"
    rm -f "$VMDIR/calibration_bench_test.go"
    rm -f "$VMDIR/calibration_bench_adapter_test.go"
    cd "$GETH_DIR"
    git checkout -- core/vm/contracts.go 2>/dev/null || true
    ok "Cleaned"
fi

# Also clean leftover temp files
rm -f "$VMDIR/calibration_bench_test.go"
rm -f "$VMDIR/calibration_bench_adapter_test.go"

# ======================================================================
# Step 1: Fork geth (always copy ALL files including CGO)
# ======================================================================
step "Step 1/7: Fork geth"

cp "$SCRIPT_DIR/contracts_vecop.go"     "$VMDIR/contracts_vecop.go"
ok "contracts_vecop.go (common: struct, RequiredGas, helpers, Go kernel)"

cp "$SCRIPT_DIR/contracts_vecop_run.go" "$VMDIR/contracts_vecop_run.go"
ok "contracts_vecop_run.go (Run: pure Go, tag: !vecop_avx2)"

cp "$SCRIPT_DIR/contracts_vecop_cgo.go" "$VMDIR/contracts_vecop_cgo.go"
ok "contracts_vecop_cgo.go (Run: CGO/AVX2, tag: vecop_avx2)"

cp "$SCRIPT_DIR/contracts_vecop_test.go" "$VMDIR/contracts_vecop_test.go"
ok "contracts_vecop_test.go"

if [ -f "$SCRIPT_DIR/precompile_fast.c" ]; then
    cp "$SCRIPT_DIR/precompile_fast.c" "$VMDIR/precompile_vecop.c.inc"
elif [ -f "$SCRIPT_DIR/precompile_vecop.c.inc" ]; then
    cp "$SCRIPT_DIR/precompile_vecop.c.inc" "$VMDIR/precompile_vecop.c.inc"
else
    fail "C kernel not found (precompile_fast.c or precompile_vecop.c.inc)"
fi
ok "precompile_vecop.c.inc (AVX2 kernel)"

# Patch contracts.go
if grep -q 'vecOpPrecompile' "$CONTRACTS"; then
    warn "contracts.go already patched -- skipping"
else
    OSAKA_START=$(grep -n 'PrecompiledContractsOsaka = PrecompiledContracts{' "$CONTRACTS" \
        | head -1 | cut -d: -f1)
    [ -n "$OSAKA_START" ] || fail "PrecompiledContractsOsaka not found"

    OSAKA_END=$(awk -v start="$OSAKA_START" '
        NR >= start { depth += gsub(/{/, "{"); depth -= gsub(/}/, "}") }
        NR > start && depth <= 0 { print NR; exit }
    ' "$CONTRACTS")
    [ -n "$OSAKA_END" ] || fail "Cannot find closing brace of Osaka map"

    sed -i "${OSAKA_END}i\\${VECOP_ENTRY}" "$CONTRACTS"
    grep -q 'vecOpPrecompile' "$CONTRACTS" || fail "Patch failed"
    ok "Patched contracts.go (Osaka map, address $VECOP_ADDR)"
fi

# ======================================================================
# Step 2: Build + test (with AVX2 tag to verify CGO compiles)
# ======================================================================
step "Step 2/7: Build & test (CGO/AVX2)"

cd "$GETH_DIR"
CGO_ENABLED=1 go build -tags vecop_avx2 ./cmd/geth 2>&1 | tail -5
ok "Build succeeded (CGO/AVX2)"

CGO_ENABLED=1 go test -tags vecop_avx2 -run TestVecOp -v ./core/vm/ 2>&1 | tail -15
ok "Tests passed (CGO/AVX2)"

# Also verify pure Go build
go build ./cmd/geth 2>&1 | tail -3
ok "Build succeeded (pure Go)"

go test -run TestVecOp -v ./core/vm/ 2>&1 | tail -3
ok "Tests passed (pure Go)"

# ======================================================================
# Step 3: Benchmark ecrecover
# ======================================================================
step "Step 3/7: Benchmark ecrecover"

cd "$GETH_DIR"
info "Running ecrecover benchmark..."

go test \
    -bench 'BenchmarkPrecompiledEcrecover/' \
    -benchtime="$BENCHTIME" \
    -count="$COUNT" \
    -timeout=10m \
    ./core/vm/ 2>&1 | tee "$SCRIPT_DIR/ecrecover_bench.txt"

ECRECOVER_NS=$(grep 'BenchmarkPrecompiled' "$SCRIPT_DIR/ecrecover_bench.txt" \
    | awk '{for(i=1;i<=NF;i++) if($i=="ns/op") print $(i-1)}' \
    | sort -n \
    | awk '{a[NR]=$1} END{print a[int((NR+1)/2)]}' || true)

[ -n "$ECRECOVER_NS" ] || fail "Could not extract ecrecover ns/op"
ok "ecrecover: ${ECRECOVER_NS} ns/op (median)"

# ======================================================================
# Step 4: Benchmark VECOP (both PureGo and AVX2)
# ======================================================================
step "Step 4/7: Benchmark VECOP (both impls)"

CALIB_BENCH="$SCRIPT_DIR/calibration/calibration_bench_test.go"
[ -f "$CALIB_BENCH" ] || fail "calibration_bench_test.go not found"

# Rewrite package name and function references
sed \
    -e 's/^package vecop_bench$/package vm/' \
    -e 's/VecopPureGo/vecOpBenchPureGo/g' \
    -e 's/VecopAVX2/vecOpBenchAVX2/g' \
    "$CALIB_BENCH" > "$VMDIR/calibration_bench_test.go"

# Adapter: bridges to the actual kernel functions.
# vecOpKernelGo is always available (in contracts_vecop.go, no build tag).
# vecOpKernelAVX2 dispatches via build tag:
#   - with vecop_avx2: calls real C/AVX2 (in contracts_vecop_cgo.go)
#   - without:         fallback to Go   (in contracts_vecop_run.go)
# We build with -tags vecop_avx2, so BOTH are the real thing.
cat > "$VMDIR/calibration_bench_adapter_test.go" << 'GOEOF'
package vm

func fillSmall(s []uint32, seed uint32) {
	for i := range s {
		seed = seed*1103515245 + 12345
		s[i] = seed & 0x7FFFFFFF
	}
}

func vecOpBenchPureGo(in, out []uint32, N int, inBit, outBit, outSide uint32, op int, mod uint32) {
	vecOpKernelGo(in, out, N, inBit, outBit, outSide, op, mod)
}

func vecOpBenchAVX2(in, out []uint32, N int, inBit, outBit, outSide uint32, op int, mod uint32) {
	vecOpKernelAVX2(in, out, N, inBit, outBit, outSide, op, mod)
}

const (
	OpAdd = vecOpAdd
	OpSub = vecOpSub
	OpMul = vecOpMul
	OpDot = vecOpDot
)
GOEOF

ok "Injected calibration benchmarks"

info "Running benchmarks (both PureGo + AVX2, ~10 min)..."

CGO_ENABLED=1 go test -tags vecop_avx2 \
    -bench 'BenchmarkCalib_' \
    -benchtime="$BENCHTIME" \
    -count="$COUNT" \
    -timeout=30m \
    ./core/vm/ 2>&1 | tee "$SCRIPT_DIR/vecop_calib.txt"

# Clean up temp files
rm -f "$VMDIR/calibration_bench_test.go"
rm -f "$VMDIR/calibration_bench_adapter_test.go"

NVECOP=$(grep -c 'BenchmarkCalib_' "$SCRIPT_DIR/vecop_calib.txt" || true)
ok "VECOP: ${NVECOP} benchmark lines"

# ======================================================================
# Step 5: Calibrate gas (both impls)
# ======================================================================
step "Step 5/7: Calibrate gas"

info "--- PureGo calibration ---"
python3 "$SCRIPT_DIR/calibration/calibrate_gas.py" \
    "$SCRIPT_DIR/vecop_calib.txt" \
    --ecrecover-ns "$ECRECOVER_NS" \
    --margin 1.2 \
    --impl "PureGo" \
    2>&1 | tee "$SCRIPT_DIR/calibration_purego.txt"

echo ""
info "--- AVX2 calibration ---"
python3 "$SCRIPT_DIR/calibration/calibrate_gas.py" \
    "$SCRIPT_DIR/vecop_calib.txt" \
    --ecrecover-ns "$ECRECOVER_NS" \
    --margin 1.2 \
    --impl "AVX2" \
    2>&1 | tee "$SCRIPT_DIR/calibration_avx2.txt"

# ======================================================================
# Step 6: Patch gas constants (use PureGo = conservative)
# ======================================================================
step "Step 6/7: Patch gas constants (PureGo = conservative)"

BASE_GAS=$(grep 'baseGas.*=' "$SCRIPT_DIR/calibration_purego.txt" \
    | grep -oP 'baseGas\s*=\s*\K[0-9]+' | head -1 || true)
PER_ELEM_GAS=$(grep 'perElemGas.*=' "$SCRIPT_DIR/calibration_purego.txt" \
    | grep -oP 'perElemGas\s*=\s*\K[0-9]+' | head -1 || true)

VECOP_FILE="$VMDIR/contracts_vecop.go"
if [ -n "$BASE_GAS" ] && [ -n "$PER_ELEM_GAS" ]; then
    info "PureGo: baseGas=$BASE_GAS, perElemGas=$PER_ELEM_GAS"
    sed -i "s/baseGas    = [0-9]*/baseGas    = $BASE_GAS/" "$VECOP_FILE"
    sed -i "s/perElemGas = [0-9]*/perElemGas = $PER_ELEM_GAS/" "$VECOP_FILE"
    ok "Patched contracts_vecop.go"
else
    warn "Could not extract gas constants -- patch manually"
fi

# ======================================================================
# Step 7: Final build & test
# ======================================================================
step "Step 7/7: Final build & test"

cd "$GETH_DIR"
CGO_ENABLED=1 go build -tags vecop_avx2 ./cmd/geth 2>&1 | tail -3
CGO_ENABLED=1 go test -tags vecop_avx2 -run TestVecOp -v ./core/vm/ 2>&1 | tail -12
ok "Final build & tests passed (AVX2)"

go build ./cmd/geth 2>&1 | tail -3
go test -run TestVecOp -v ./core/vm/ 2>&1 | tail -3
ok "Final build & tests passed (pure Go)"

# ======================================================================
# Summary
# ======================================================================
echo ""
echo -e "${BOLD}======================================================${NC}"
echo -e "${BOLD}  Done!${NC}"
echo -e "${BOLD}======================================================${NC}"
echo ""
echo "  ecrecover:          ${ECRECOVER_NS} ns/op"
echo "  PureGo gas:         baseGas=${BASE_GAS:-??}, perElemGas=${PER_ELEM_GAS:-??}"
echo ""
echo "  Output files:"
echo "    ecrecover_bench.txt        ecrecover measurements"
echo "    vecop_calib.txt            VECOP benchmarks (both impls)"
echo "    calibration_purego.txt     gas calibration (PureGo)"
echo "    calibration_avx2.txt       gas calibration (AVX2)"
echo ""
echo "  Geth ready at: $GETH_DIR"
echo ""
echo "  Build commands:"
echo "    go build ./cmd/geth                                  # pure Go"
echo "    CGO_ENABLED=1 go build -tags vecop_avx2 ./cmd/geth   # AVX2"
echo ""
echo "  Undo: $SCRIPT_DIR/create_vecop_fork.sh $GETH_DIR --undo"
echo ""
