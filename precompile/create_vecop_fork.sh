#!/usr/bin/env bash
set -euo pipefail

# ======================================================================
# create_vecop_fork.sh
#
# Creates a geth fork with the VECOP precompile at address 0x20.
#
# What it does:
#   1. Copies precompile Go + C files into core/vm/
#   2. Patches contracts.go: adds VECOP to PrecompiledContractsOsaka
#   3. Builds geth to verify
#
# Usage:
#   ./create_vecop_fork.sh ~/go-ethereum            # pure Go (default)
#   ./create_vecop_fork.sh ~/go-ethereum --avx2      # CGO/AVX2
#   ./create_vecop_fork.sh ~/go-ethereum --undo      # revert all changes
#   ./create_vecop_fork.sh ~/go-ethereum --check      # dry-run, no changes
#
# Requirements: Go 1.22+, GCC (for --avx2)
# ======================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
GETH_DIR="${1:-${GETH_DIR:-$HOME/go-ethereum}}"
MODE="${2:-}"
VMDIR="$GETH_DIR/core/vm"
CONTRACTS="$VMDIR/contracts.go"

# Address 0x20 (32): first free single-byte above BLS 0x11, below p256 0x100
VECOP_ADDR="0x20"
VECOP_ENTRY='	common.BytesToAddress([]byte{0x20}): &vecOpPrecompile{}, // VECOP precompile'

CYAN='\033[0;36m'; GREEN='\033[0;32m'; RED='\033[0;31m'
YELLOW='\033[0;33m'; BOLD='\033[1m'; NC='\033[0m'
info()  { echo -e "${CYAN}[INFO]${NC}  $*"; }
ok()    { echo -e "${GREEN}[ OK ]${NC}  $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
fail()  { echo -e "${RED}[FAIL]${NC}  $*"; exit 1; }

echo ""
echo -e "${BOLD}======================================================${NC}"
echo -e "${BOLD}  VECOP Precompile -- Geth Fork${NC}"
echo -e "${BOLD}======================================================${NC}"
echo ""
echo "  geth dir:  $GETH_DIR"
echo "  address:   $VECOP_ADDR"
echo "  mode:      ${MODE:---pure-go (default)}"
echo ""

[ -f "$CONTRACTS" ] || fail "contracts.go not found at $CONTRACTS"

# ======================================================================
# --undo
# ======================================================================
if [ "$MODE" = "--undo" ]; then
    info "Reverting VECOP changes..."
    rm -f "$VMDIR/contracts_vecop.go"
    rm -f "$VMDIR/contracts_vecop_run.go"
    rm -f "$VMDIR/contracts_vecop_cgo.go"
    rm -f "$VMDIR/contracts_vecop_test.go"
    rm -f "$VMDIR/precompile_vecop.h"
    rm -f "$VMDIR/precompile_vecop.c.inc"
    ok "Removed VECOP files from core/vm/"

    cd "$GETH_DIR"
    git checkout -- core/vm/contracts.go 2>/dev/null \
        && ok "Restored contracts.go from git" \
        || warn "Could not restore contracts.go (not in git?)"
    ok "Undo complete."
    exit 0
fi

# ======================================================================
# --check (dry run)
# ======================================================================
if [ "$MODE" = "--check" ]; then
    info "Dry run -- checking what would be done..."
    echo ""

    # Check Osaka map
    if grep -q 'PrecompiledContractsOsaka' "$CONTRACTS"; then
        ok "PrecompiledContractsOsaka found"
    else
        fail "PrecompiledContractsOsaka NOT found"
    fi

    if grep -q 'vecOpPrecompile' "$CONTRACTS"; then
        warn "vecOpPrecompile already in contracts.go"
    else
        ok "vecOpPrecompile not yet present (will be added)"
    fi

    # Check address conflict
    if grep -q '0x20' "$CONTRACTS"; then
        warn "Address 0x20 appears in contracts.go -- check for conflict"
    else
        ok "Address 0x20 is free"
    fi

    echo ""
    info "Files that would be added to $VMDIR:"
    echo "    contracts_vecop.go       (struct + RequiredGas + helpers)"
    echo "    contracts_vecop_run.go   (pure Go Run method)"
    if [ "$MODE" = "--avx2" ]; then
        echo "    contracts_vecop_cgo.go   (CGO/AVX2 Run method)"
        echo "    precompile_vecop.h       (C header)"
        echo "    precompile_vecop.c.inc   (C kernel)"
    fi
    echo ""
    ok "Dry run complete. Remove --check to apply."
    exit 0
fi

# ======================================================================
# Step 1: Copy precompile files
# ======================================================================
info "Step 1: Copying precompile files to core/vm/"

cp "$SCRIPT_DIR/contracts_vecop.go"     "$VMDIR/contracts_vecop.go"
ok "contracts_vecop.go (struct, RequiredGas, helpers)"

cp "$SCRIPT_DIR/contracts_vecop_run.go" "$VMDIR/contracts_vecop_run.go"
ok "contracts_vecop_run.go (pure Go Run, tag: !vecop_avx2)"

cp "$SCRIPT_DIR/contracts_vecop_test.go" "$VMDIR/contracts_vecop_test.go"
ok "contracts_vecop_test.go (test suite)"

if [ "$MODE" = "--avx2" ]; then
    cp "$SCRIPT_DIR/contracts_vecop_cgo.go" "$VMDIR/contracts_vecop_cgo.go"
    ok "contracts_vecop_cgo.go (CGO/AVX2 Run, tag: vecop_avx2)"

    if [ -f "$SCRIPT_DIR/precompile_vecop.h" ]; then
        cp "$SCRIPT_DIR/precompile_vecop.h" "$VMDIR/precompile_vecop.h"
    elif [ -f "$SCRIPT_DIR/precompile_fast.h" ]; then
        cp "$SCRIPT_DIR/precompile_fast.h" "$VMDIR/precompile_vecop.h"
    else
        fail "C header not found (precompile_vecop.h or precompile_fast.h)"
    fi
    ok "precompile_vecop.h"

    # .c -> .c.inc to prevent CGO from auto-compiling it
    # (the CGO file #includes it)
    if [ -f "$SCRIPT_DIR/precompile_fast.c" ]; then
        cp "$SCRIPT_DIR/precompile_fast.c" "$VMDIR/precompile_vecop.c.inc"
    elif [ -f "$SCRIPT_DIR/precompile_vecop.c.inc" ]; then
        cp "$SCRIPT_DIR/precompile_vecop.c.inc" "$VMDIR/precompile_vecop.c.inc"
    else
        fail "C kernel not found (precompile_fast.c or precompile_vecop.c.inc)"
    fi
    ok "precompile_vecop.c.inc (AVX2 kernel)"
else
    # Clean up CGO files from previous --avx2 runs
    rm -f "$VMDIR/contracts_vecop_cgo.go"
    rm -f "$VMDIR/precompile_vecop.h"
    rm -f "$VMDIR/precompile_vecop.c.inc"
fi

# ======================================================================
# Step 2: Patch contracts.go
# ======================================================================
info "Step 2: Patching contracts.go"

if grep -q 'vecOpPrecompile' "$CONTRACTS"; then
    warn "contracts.go already contains vecOpPrecompile -- skipping patch"
else
    # Find PrecompiledContractsOsaka map and its closing brace.
    OSAKA_START=$(grep -n 'PrecompiledContractsOsaka = PrecompiledContracts{' "$CONTRACTS" \
        | head -1 | cut -d: -f1)
    [ -n "$OSAKA_START" ] || fail "PrecompiledContractsOsaka not found in contracts.go"

    # Find closing } of the map
    OSAKA_END=$(awk -v start="$OSAKA_START" '
        NR >= start { depth += gsub(/{/, "{"); depth -= gsub(/}/, "}") }
        NR > start && depth <= 0 { print NR; exit }
    ' "$CONTRACTS")
    [ -n "$OSAKA_END" ] || fail "Cannot find closing brace of Osaka map"

    info "  Osaka map: lines $OSAKA_START..$OSAKA_END"

    # Insert our entry just before the closing }
    sed -i "${OSAKA_END}i\\${VECOP_ENTRY}" "$CONTRACTS"

    if grep -q 'vecOpPrecompile' "$CONTRACTS"; then
        ok "Added vecOpPrecompile to PrecompiledContractsOsaka"
    else
        fail "Patch failed"
    fi
fi

# Show context
echo ""
info "Patched section:"
grep -n -B1 -A1 'vecOpPrecompile' "$CONTRACTS" | head -6
echo ""

# ======================================================================
# Step 3: Build
# ======================================================================
info "Step 3: Building geth"

cd "$GETH_DIR"

if [ "$MODE" = "--avx2" ]; then
    info "CGO build with vecop_avx2 tag..."
    CGO_ENABLED=1 go build -tags vecop_avx2 ./cmd/geth 2>&1 | tail -5
    BUILD_CMD="CGO_ENABLED=1 go build -tags vecop_avx2 ./cmd/geth"
else
    info "Pure Go build..."
    go build ./cmd/geth 2>&1 | tail -5
    BUILD_CMD="go build ./cmd/geth"
fi
ok "Build succeeded"

# ======================================================================
# Step 4: Run tests
# ======================================================================
info "Step 4: Running VECOP tests"

cd "$GETH_DIR"

if [ "$MODE" = "--avx2" ]; then
    CGO_ENABLED=1 go test -tags vecop_avx2 -run TestVecOp -v ./core/vm/ 2>&1 | tail -20
else
    go test -run TestVecOp -v ./core/vm/ 2>&1 | tail -20
fi
ok "All tests passed"

# ======================================================================
# Summary
# ======================================================================
echo ""
echo -e "${BOLD}======================================================${NC}"
echo -e "${BOLD}  Success!${NC}"
echo -e "${BOLD}======================================================${NC}"
echo ""
echo "  Files in core/vm/:"
ls -1 "$VMDIR"/contracts_vecop*.go "$VMDIR"/precompile_vecop* 2>/dev/null \
    | while read -r f; do echo "    $(basename "$f")"; done || true
echo ""
echo "  Patch in contracts.go:"
echo "    PrecompiledContractsOsaka += vecOpPrecompile at $VECOP_ADDR"
echo ""
echo "  Build:"
echo "    $BUILD_CMD"
echo ""
echo "  Solidity:"
echo '    address constant VECOP = address(0x20);'
echo '    (bool ok, bytes memory out) = VECOP.staticcall(payload);'
echo ""
echo "  Gas calibration:"
echo "    Update baseGas/perLaneGas in contracts_vecop.go"
echo "    after running: python3 calibrate_gas.py --ecrecover-ns <your_ns>"
echo ""
echo "  Undo:"
echo "    $0 $GETH_DIR --undo"
echo ""
