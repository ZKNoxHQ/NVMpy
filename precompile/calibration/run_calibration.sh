#!/usr/bin/env bash
set -euo pipefail

# ======================================================================
# run_calibration.sh -- Benchmark VECOP + calibrate gas constants
#
# Usage:
#   ./run_calibration.sh                          # VECOP only (default ratio)
#   ./run_calibration.sh --geth-dir ~/go-ethereum # + geth reference calibration
#   ./run_calibration.sh --ratio 0.040            # override gas/ns ratio
# ======================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

CYAN="[0;36m"; GREEN="[0;32m"; RED="[0;31m"
BOLD="[1m"; NC="[0m"
info()  { echo -e "${CYAN}[INFO]${NC}  $*"; }
ok()    { echo -e "${GREEN}[OK]${NC}    $*"; }
fail()  { echo -e "${RED}[FAIL]${NC}  $*"; }

GETH_DIR=""
RATIO_ARG=""
MARGIN="1.2"
IMPL="AVX2"
BENCHTIME="2s"
COUNT="3"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --geth-dir)   GETH_DIR="$2"; shift 2 ;;
        --ratio)      RATIO_ARG="--ratio $2"; shift 2 ;;
        --margin)     MARGIN="$2"; shift 2 ;;
        --impl)       IMPL="$2"; shift 2 ;;
        --benchtime)  BENCHTIME="$2"; shift 2 ;;
        --count)      COUNT="$2"; shift 2 ;;
        *)            echo "Unknown arg: $1"; exit 1 ;;
    esac
done

info "Checking prerequisites..."
command -v go       &>/dev/null || { fail "Go not found"; exit 1; }
command -v gcc      &>/dev/null || { fail "GCC not found"; exit 1; }
command -v python3  &>/dev/null || { fail "python3 not found"; exit 1; }
ok "go, gcc, python3 found"

echo ""
echo -e "${BOLD}  Step 1: VECOP calibration benchmarks${NC}"
echo ""
info "Running (benchtime=${BENCHTIME}, count=${COUNT})..."

CGO_ENABLED=1 go test     -bench "BenchmarkCalib_"     -benchtime="${BENCHTIME}"     -count="${COUNT}"     -timeout=30m     . 2>&1 | tee vecop_calib.txt

NVECOP=$(grep -c "BenchmarkCalib_" vecop_calib.txt || true)
ok "VECOP: ${NVECOP} benchmark lines"

GETH_BENCH_ARG=""
if [ -n "$GETH_DIR" ]; then
    echo ""
    echo -e "${BOLD}  Step 2: Geth reference benchmarks${NC}"
    echo ""
    if [ ! -d "$GETH_DIR/core/vm" ]; then
        fail "No core/vm/ in $GETH_DIR"; exit 1
    fi
    info "Running geth precompile benchmarks..."
    pushd "$GETH_DIR" > /dev/null
    go test         -bench "BenchmarkPrecompiled"         -benchtime="${BENCHTIME}"         -count="${COUNT}"         -timeout=30m         ./core/vm/ 2>&1 | tee "$SCRIPT_DIR/geth_calib.txt"
    popd > /dev/null
    NGETH=$(grep -c "Benchmark" "$SCRIPT_DIR/geth_calib.txt" || true)
    ok "Geth: ${NGETH} benchmark lines"
    GETH_BENCH_ARG="--geth-bench geth_calib.txt"
fi

echo ""
echo -e "${BOLD}  Step 3: Gas calibration${NC}"
echo ""

python3 calibrate_gas.py     vecop_calib.txt     ${GETH_BENCH_ARG}     ${RATIO_ARG}     --margin "${MARGIN}"     --impl "${IMPL}"     2>&1 | tee calibration.txt

echo ""
echo -e "${BOLD}  Output files:${NC}"
echo "  vecop_calib.txt    Raw benchmark data"
[ -f geth_calib.txt ] && echo "  geth_calib.txt     Geth reference data"
echo "  calibration.txt    Gas report + Go code"
echo ""
ok "Done."
