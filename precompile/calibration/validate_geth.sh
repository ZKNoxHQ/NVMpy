#!/usr/bin/env bash
set -euo pipefail

# ======================================================================
# validate_geth.sh -- Inspect geth repo, validate assumptions, extract
# the exact patterns needed for VECOP precompile integration.
#
# Usage:
#   ./validate_geth.sh ~/go-ethereum
#   GETH_DIR=~/go-ethereum ./validate_geth.sh
#
# Output:
#   geth_report.txt          Full report (human-readable)
#   geth_extracts/           Directory with extracted file sections
#     contracts_go.txt       Relevant sections of contracts.go
#     precompile_maps.txt    All precompile map definitions
#     address_map.txt        All used precompile addresses
#     go_env.txt             Go environment info
# ======================================================================

GETH_DIR="${1:-${GETH_DIR:-$HOME/go-ethereum}}"
OUT_DIR="geth_extracts"
REPORT="geth_report.txt"

CYAN='\033[0;36m'; GREEN='\033[0;32m'; RED='\033[0;31m'
YELLOW='\033[0;33m'; BOLD='\033[1m'; NC='\033[0m'
info()  { echo -e "${CYAN}[INFO]${NC}  $*"; }
ok()    { echo -e "${GREEN}[ OK ]${NC}  $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
fail()  { echo -e "${RED}[FAIL]${NC}  $*"; }
both()  { echo "$*"; echo "$*" >> "$REPORT"; }

rm -rf "$OUT_DIR" "$REPORT"
mkdir -p "$OUT_DIR"
: > "$REPORT"

echo -e "${BOLD}"
echo "======================================================"
echo "  VECOP Precompile -- Geth Validation Report"
echo "======================================================"
echo -e "${NC}"

# ------------------------------------------------------------------
# 1. Basic repo check
# ------------------------------------------------------------------
both "=== 1. Repository ==="

if [ ! -d "$GETH_DIR/.git" ]; then
    fail "$GETH_DIR is not a git repo"
    exit 1
fi
ok "Git repo: $GETH_DIR"
echo "  repo: $GETH_DIR" >> "$REPORT"

cd "$GETH_DIR"

BRANCH=$(git branch --show-current 2>/dev/null || echo "detached")
COMMIT=$(git rev-parse --short HEAD 2>/dev/null || echo "unknown")
TAG=$(git describe --tags --abbrev=0 2>/dev/null || echo "none")
both "  branch: $BRANCH"
both "  commit: $COMMIT"
both "  tag:    $TAG"

# ------------------------------------------------------------------
# 2. Go environment
# ------------------------------------------------------------------
both ""
both "=== 2. Go environment ==="

go version >> "$OUT_DIR/go_env.txt" 2>&1
go env GOROOT GOPATH CGO_ENABLED CC >> "$OUT_DIR/go_env.txt" 2>&1
both "  $(go version)"
both "  CGO_ENABLED=$(go env CGO_ENABLED)"
both "  CC=$(go env CC)"

# ------------------------------------------------------------------
# 3. Key files exist
# ------------------------------------------------------------------
both ""
both "=== 3. File structure ==="

CONTRACTS="core/vm/contracts.go"
VMDIR="core/vm"

REQUIRED_FILES=(
    "core/vm/contracts.go"
    "core/vm/evm.go"
    "core/vm/interpreter.go"
)

ALL_OK=true
for f in "${REQUIRED_FILES[@]}"; do
    if [ -f "$f" ]; then
        ok "$f"
        echo "  [OK] $f" >> "$REPORT"
    else
        fail "$f MISSING"
        echo "  [FAIL] $f MISSING" >> "$REPORT"
        ALL_OK=false
    fi
done

if [ "$ALL_OK" = false ]; then
    fail "Missing critical files. Is this a geth checkout?"
    exit 1
fi

# List all .go files in core/vm/ for reference
both ""
both "  Files in core/vm/:"
ls -1 "$VMDIR"/*.go 2>/dev/null | while read f; do
    echo "    $(basename "$f")" >> "$REPORT"
done
both "  ($(ls -1 "$VMDIR"/*.go 2>/dev/null | wc -l) .go files)"

# ------------------------------------------------------------------
# 4. Package & imports in contracts.go
# ------------------------------------------------------------------
both ""
both "=== 4. contracts.go analysis ==="

CFILE="$CONTRACTS"
CLINES=$(wc -l < "$CFILE")
both "  $CFILE: $CLINES lines"

# Package declaration
PKG=$(head -5 "$CFILE" | grep '^package ' || echo "NOT FOUND")
both "  package: $PKG"
echo "$PKG" >> "$OUT_DIR/contracts_go.txt"

# ------------------------------------------------------------------
# 5. Precompile maps -- this is the critical part
# ------------------------------------------------------------------
both ""
both "=== 5. Precompile maps ==="

# Find all map definitions like:
#   PrecompiledContractsXxx = map[common.Address]PrecompiledContract{
grep -n 'PrecompiledContracts.*= map\[common.Address\]' "$CFILE" \
    > "$OUT_DIR/precompile_maps.txt" 2>/dev/null || true

MAP_COUNT=$(wc -l < "$OUT_DIR/precompile_maps.txt")
both "  Found $MAP_COUNT precompile maps:"

while IFS= read -r line; do
    both "    $line"
done < "$OUT_DIR/precompile_maps.txt"

# Extract the LATEST (most recent fork) map fully
# Usually the last one is the active one (Cancun, Prague, etc.)
LATEST_MAP_LINE=$(tail -1 "$OUT_DIR/precompile_maps.txt" | cut -d: -f1)
LATEST_MAP_NAME=$(tail -1 "$OUT_DIR/precompile_maps.txt" | sed 's/.*\(PrecompiledContracts[A-Za-z]*\).*/\1/')

if [ -n "$LATEST_MAP_LINE" ]; then
    both ""
    both "  Latest map: $LATEST_MAP_NAME (line $LATEST_MAP_LINE)"

    # Extract from map start to closing brace
    # Find the closing } by looking for a line that's just }
    END_LINE=$(awk -v start="$LATEST_MAP_LINE" '
        NR >= start { depth += gsub(/{/, "{"); depth -= gsub(/}/, "}") }
        NR >= start && depth <= 0 { print NR; exit }
    ' "$CFILE")

    if [ -n "$END_LINE" ]; then
        both "  Extracting lines $LATEST_MAP_LINE..$END_LINE"
        sed -n "${LATEST_MAP_LINE},${END_LINE}p" "$CFILE" > "$OUT_DIR/latest_map.txt"
        echo "" >> "$OUT_DIR/contracts_go.txt"
        echo "// --- Latest precompile map ($LATEST_MAP_NAME) ---" >> "$OUT_DIR/contracts_go.txt"
        cat "$OUT_DIR/latest_map.txt" >> "$OUT_DIR/contracts_go.txt"
    fi
fi

# ------------------------------------------------------------------
# 6. All used precompile addresses
# ------------------------------------------------------------------
both ""
both "=== 6. Precompile address allocation ==="

# Pattern: common.BytesToAddress([]byte{...})
grep -n 'BytesToAddress.*\[\]byte{' "$CFILE" \
    | sort -t'{' -k2 -n \
    > "$OUT_DIR/address_map.txt" 2>/dev/null || true

both "  Currently used addresses:"
while IFS= read -r line; do
    both "    $line"
done < "$OUT_DIR/address_map.txt"

# Check if 0x0b (11) is free
if grep -q 'byte{0x0*[bB]}' "$CFILE" || grep -q 'byte{11}' "$CFILE"; then
    warn "Address 0x0b appears ALREADY USED"
    echo "  [WARN] 0x0b TAKEN" >> "$REPORT"
else
    ok "Address 0x0b (11) is FREE"
    echo "  [OK] 0x0b FREE" >> "$REPORT"
fi

# Find highest used address
HIGHEST=$(grep -oP 'byte\{0x([0-9a-fA-F]+)\}' "$CFILE" \
    | sed 's/byte{0x//;s/}//' \
    | sort -f | tail -1 || echo "?")
both "  Highest address in use: 0x$HIGHEST"

# ------------------------------------------------------------------
# 7. PrecompiledContract interface
# ------------------------------------------------------------------
both ""
both "=== 7. PrecompiledContract interface ==="

# Find the interface definition
IFACE_LINE=$(grep -n 'type PrecompiledContract interface' "$CFILE" | head -1 | cut -d: -f1)
if [ -n "$IFACE_LINE" ]; then
    IFACE_END=$(awk -v start="$IFACE_LINE" '
        NR >= start { depth += gsub(/{/, "{"); depth -= gsub(/}/, "}") }
        NR >= start && depth <= 0 { print NR; exit }
    ' "$CFILE")
    both "  Interface (lines $IFACE_LINE..$IFACE_END):"
    sed -n "${IFACE_LINE},${IFACE_END}p" "$CFILE" | while IFS= read -r line; do
        both "    $line"
    done
    echo "" >> "$OUT_DIR/contracts_go.txt"
    echo "// --- PrecompiledContract interface ---" >> "$OUT_DIR/contracts_go.txt"
    sed -n "${IFACE_LINE},${IFACE_END}p" "$CFILE" >> "$OUT_DIR/contracts_go.txt"
else
    warn "PrecompiledContract interface not found in contracts.go"
    # Might be in a different file
    IFACE_FILE=$(grep -rln 'type PrecompiledContract interface' "$VMDIR"/ 2>/dev/null | head -1)
    if [ -n "$IFACE_FILE" ]; then
        both "  Found in: $IFACE_FILE"
        grep -A 10 'type PrecompiledContract interface' "$IFACE_FILE" | while IFS= read -r line; do
            both "    $line"
        done
    fi
fi

# ------------------------------------------------------------------
# 8. How existing precompiles are structured
# ------------------------------------------------------------------
both ""
both "=== 8. Existing precompile pattern ==="

# Show ecrecover as reference (the simplest one)
ECR_LINE=$(grep -n 'type ecrecover struct' "$CFILE" | head -1 | cut -d: -f1 || true)
if [ -z "$ECR_LINE" ]; then
    ECR_LINE=$(grep -rn 'type ecrecover struct' "$VMDIR"/ 2>/dev/null | head -1 | cut -d: -f2 || true)
fi

if [ -n "$ECR_LINE" ]; then
    # Extract ecrecover RequiredGas + Run (approx 30 lines)
    both "  ecrecover pattern (first 5 lines):"
    sed -n "${ECR_LINE},$((ECR_LINE+5))p" "$CFILE" | while IFS= read -r line; do
        both "    $line"
    done
fi

# ------------------------------------------------------------------
# 9. ActivePrecompiles / fork selection
# ------------------------------------------------------------------
both ""
both "=== 9. Fork-based precompile activation ==="

# How does geth pick which map to use?
grep -n 'ActivePrecompiles\|activePrecompiles\|PrecompiledContracts' \
    "$VMDIR"/evm.go "$VMDIR"/interpreter.go "$VMDIR"/contracts.go 2>/dev/null \
    | grep -v '//' \
    | head -20 \
    > "$OUT_DIR/activation.txt" 2>/dev/null || true

while IFS= read -r line; do
    both "  $line"
done < "$OUT_DIR/activation.txt"

# Find the function that selects precompiles per fork
SELECTOR=$(grep -n 'func.*[Aa]ctive[Pp]recompiles\|func.*[Pp]recompiled[Cc]ontracts' \
    "$VMDIR"/*.go 2>/dev/null | head -5 || true)
if [ -n "$SELECTOR" ]; then
    both ""
    both "  Precompile selector function(s):"
    echo "$SELECTOR" | while IFS= read -r line; do
        both "    $line"
    done
fi

# ------------------------------------------------------------------
# 10. Existing .c files in core/vm (CGO precedent)
# ------------------------------------------------------------------
both ""
both "=== 10. CGO / C files in core/vm ==="

C_FILES=$(find "$VMDIR" -name '*.c' -o -name '*.h' -o -name '*.s' 2>/dev/null || true)
if [ -n "$C_FILES" ]; then
    both "  Existing C/asm files:"
    echo "$C_FILES" | while IFS= read -r f; do
        both "    $f"
    done
else
    both "  No .c / .h / .s files in core/vm/"
    both "  (VECOP will be the first CGO in this package)"
fi

# Check if any other package uses CGO
CGO_PACKAGES=$(grep -rl 'import "C"' --include='*.go' . 2>/dev/null \
    | sed 's|/[^/]*$||' | sort -u | head -10 || true)
if [ -n "$CGO_PACKAGES" ]; then
    both ""
    both "  Packages using CGO elsewhere in geth:"
    echo "$CGO_PACKAGES" | while IFS= read -r p; do
        both "    $p"
    done
fi

# ------------------------------------------------------------------
# 11. Build tags check
# ------------------------------------------------------------------
both ""
both "=== 11. Build tags ==="

TAGS=$(grep -rn '//go:build\|// +build' "$VMDIR"/*.go 2>/dev/null | head -10 || true)
if [ -n "$TAGS" ]; then
    both "  Existing build tags in core/vm/:"
    echo "$TAGS" | while IFS= read -r line; do
        both "    $line"
    done
else
    both "  No build tags in core/vm/ (plain build)"
fi

# ------------------------------------------------------------------
# 12. Summary & recommendations
# ------------------------------------------------------------------
both ""
both "======================================================"
both "  SUMMARY"
both "======================================================"

# Re-check address
if grep -q 'byte{0x0*[bB]}' "$CFILE" || grep -q 'byte{11}' "$CFILE"; then
    ADDR_STATUS="TAKEN"
else
    ADDR_STATUS="FREE"
fi

both ""
both "  geth version:     $TAG ($COMMIT)"
both "  latest fork map:  $LATEST_MAP_NAME"
both "  address 0x0b:     $ADDR_STATUS"
both "  CGO in core/vm:   $([ -n "$C_FILES" ] && echo 'YES' || echo 'NO (will be first)')"
both "  interface:         RequiredGas(input []byte) uint64 + Run(input []byte) ([]byte, error)"
both ""

echo ""
echo -e "${BOLD}Files extracted to: $OUT_DIR/${NC}"
echo ""
ls -la "$OUT_DIR"/
echo ""
ok "Report saved to: $REPORT"
echo ""
echo "Next: send me geth_report.txt and geth_extracts/ contents,"
echo "and I will generate the exact patch files."
