#!/usr/bin/env bash
set -euo pipefail

# ======================================================================
# setup_and_calibrate.sh
#
# From scratch: install deps, clone geth, bench ecrecover, bench VECOP,
# calibrate gas constants.
#
# Usage:
#   chmod +x setup_and_calibrate.sh
#   ./setup_and_calibrate.sh
#
# If you already have Go/GCC, it skips installation.
# If you already have geth cloned, set GETH_DIR:
#   GETH_DIR=~/go-ethereum ./setup_and_calibrate.sh
# ======================================================================

CYAN='\033[0;36m'; GREEN='\033[0;32m'; RED='\033[0;31m'
BOLD='\033[1m'; NC='\033[0m'
info()  { echo -e "${CYAN}[INFO]${NC}  $*"; }
ok()    { echo -e "${GREEN}[OK]${NC}    $*"; }
fail()  { echo -e "${RED}[FAIL]${NC}  $*"; exit 1; }
step()  { echo ""; echo -e "${BOLD}=== $1 ===${NC}"; echo ""; }

GETH_DIR="${GETH_DIR:-}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# ------------------------------------------------------------------
# Step 1: Go
# ------------------------------------------------------------------
step "Step 1/6: Go"

if command -v go &>/dev/null; then
    ok "Go already installed: $(go version)"
else
    info "Installing Go 1.22.5..."
    GO_TAR="go1.22.5.linux-amd64.tar.gz"
    if [[ "$(uname -m)" == "aarch64" ]]; then
        GO_TAR="go1.22.5.linux-arm64.tar.gz"
    fi
    if [[ "$(uname -s)" == "Darwin" ]]; then
        if [[ "$(uname -m)" == "arm64" ]]; then
            GO_TAR="go1.22.5.darwin-arm64.tar.gz"
        else
            GO_TAR="go1.22.5.darwin-amd64.tar.gz"
        fi
    fi
    curl -sLO "https://go.dev/dl/${GO_TAR}"
    sudo rm -rf /usr/local/go
    sudo tar -C /usr/local -xzf "${GO_TAR}"
    rm "${GO_TAR}"
    export PATH="/usr/local/go/bin:$PATH"

    # Persist in shell profile
    if ! grep -q '/usr/local/go/bin' ~/.bashrc 2>/dev/null; then
        echo 'export PATH="/usr/local/go/bin:$PATH"' >> ~/.bashrc
    fi
    ok "Go installed: $(go version)"
fi

# ------------------------------------------------------------------
# Step 2: GCC + build deps
# ------------------------------------------------------------------
step "Step 2/6: GCC & build tools"

if command -v gcc &>/dev/null; then
    ok "GCC: $(gcc --version | head -1)"
else
    info "Installing GCC..."
    if command -v apt &>/dev/null; then
        sudo apt update && sudo apt install -y build-essential
    elif command -v dnf &>/dev/null; then
        sudo dnf groupinstall -y "Development Tools"
    elif command -v brew &>/dev/null; then
        # macOS: Xcode CLT
        xcode-select --install 2>/dev/null || true
    else
        fail "Cannot install GCC automatically. Install build-essential manually."
    fi
    ok "GCC installed"
fi

# Python3 (for calibration script)
if command -v python3 &>/dev/null; then
    ok "Python3: $(python3 --version)"
else
    info "Installing python3..."
    if command -v apt &>/dev/null; then
        sudo apt install -y python3
    elif command -v brew &>/dev/null; then
        brew install python3
    fi
fi

# ------------------------------------------------------------------
# Step 3: Clone geth
# ------------------------------------------------------------------
step "Step 3/6: go-ethereum"

if [ -z "$GETH_DIR" ]; then
    GETH_DIR="$HOME/go-ethereum"
fi

if [ -d "$GETH_DIR/core/vm" ]; then
    ok "geth already at $GETH_DIR"
    cd "$GETH_DIR"
    info "Current branch: $(git branch --show-current 2>/dev/null || echo 'N/A')"
else
    info "Cloning go-ethereum into $GETH_DIR..."
    git clone --depth 1 https://github.com/ethereum/go-ethereum.git "$GETH_DIR"
    ok "Cloned"
fi

# Quick build check (downloads modules, compiles)
cd "$GETH_DIR"
info "Building geth (first time takes a minute)..."
make geth 2>&1 | tail -3
ok "geth built"

# ------------------------------------------------------------------
# Step 4: Bench ecrecover on this machine
# ------------------------------------------------------------------
step "Step 4/6: Benchmark ecrecover"

info "Running ecrecover benchmark (3 runs, 2s each)..."
cd "$GETH_DIR"

ECRECOVER_FILE="$SCRIPT_DIR/ecrecover_bench.txt"
go test \
    -bench 'BenchmarkPrecompiledEcrecover/' \
    -benchtime=2s \
    -count=3 \
    -timeout=10m \
    ./core/vm/ 2>&1 | tee "$ECRECOVER_FILE"

# Extract median ns
ECRECOVER_NS=$(grep 'BenchmarkPrecompiled' "$ECRECOVER_FILE" \
    | awk '{print $3}' \
    | sort -n \
    | awk 'NR==int((NR+1)/2)')

if [ -z "$ECRECOVER_NS" ]; then
    fail "Could not extract ecrecover ns/op from benchmark output"
fi
ok "ecrecover: ${ECRECOVER_NS} ns/op (median)"

# ------------------------------------------------------------------
# Step 5: Bench VECOP (PureGo + AVX2)
# ------------------------------------------------------------------
step "Step 5/6: Benchmark VECOP"

cd "$SCRIPT_DIR"

# Verify VECOP module is here
for f in go.mod vecop_purego.go vecop_avx2.go precompile_fast.c \
         precompile_fast.h vecop_test.go calibration_bench_test.go; do
    [ -f "$f" ] || fail "Missing $f in $SCRIPT_DIR"
done

info "Running VECOP tests first..."
CGO_ENABLED=1 go test -count=1 . || fail "Tests failed"
ok "All tests pass"

info "Running VECOP calibration benchmarks (11 sizes x 4 ops x 2 impls)..."
info "This takes 5-10 minutes..."

CGO_ENABLED=1 go test \
    -bench 'BenchmarkCalib_' \
    -benchtime=2s \
    -count=3 \
    -timeout=30m \
    . 2>&1 | tee vecop_calib.txt

NVECOP=$(grep -c 'BenchmarkCalib_' vecop_calib.txt || true)
ok "VECOP: ${NVECOP} benchmark lines"

# ------------------------------------------------------------------
# Step 6: Calibrate gas
# ------------------------------------------------------------------
step "Step 6/6: Calibrate gas constants"

python3 calibrate_gas.py \
    vecop_calib.txt \
    --ecrecover-ns "$ECRECOVER_NS" \
    --margin 1.2 \
    --impl AVX2 \
    2>&1 | tee calibration.txt

echo ""
echo -e "${BOLD}======================================${NC}"
echo -e "${BOLD}  Done!${NC}"
echo -e "${BOLD}======================================${NC}"
echo ""
echo "  Output files in: $SCRIPT_DIR"
echo "    ecrecover_bench.txt    ecrecover reference data"
echo "    vecop_calib.txt        VECOP benchmark data"
echo "    calibration.txt        Gas report + Go code"
echo ""
echo "  Copy the RequiredGas() function from calibration.txt"
echo "  into your geth fork's core/vm/contracts_vecop.go"
echo ""
ok "All done."
