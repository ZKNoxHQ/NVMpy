#!/usr/bin/env bash
# =============================================================================
# gasview.sh — Display current VECOP gas table from precompile/vecop_gas_table.go
# Usage: ./gasview.sh
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TABLE="$SCRIPT_DIR/precompile/vecop_gas_table.go"

B='\033[1m'; G='\033[0;32m'; C='\033[0;36m'; NC='\033[0m'

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${NC}"
echo -e "${B}  NVMpy Gas Table${NC}"
echo -e "${B}═══════════════════════════════════════════════════════${NC}"
echo ""

if [ ! -f "$TABLE" ]; then
    echo "  No vecop_gas_table.go found (not yet generated)."
    echo "  Run: make test_precompile  (creates defaults)"
    echo "       make calibrate        (measures and calibrates)"
    exit 0
fi

# Check if calibrated
if grep -q "vecopGasCalibrated = true" "$TABLE"; then
    echo -e "  Status: ${G}CALIBRATED${NC}"
else
    echo -e "  Status: ${C}DEFAULT (uncalibrated)${NC}"
fi

# Extract metadata from comment
META=$(head -12 "$TABLE" | grep "ecrecover\|PROVISIONAL\|builds" || echo "  (no metadata)")
echo "  $META"
echo ""

# Parse and display the table
python3 << PYEOF
import re

sizes = [1 << k for k in range(11)]
op_names = ["ADD", "SUB", "MUL", "DOT", "PERMUTE", "WHERE", "REPEAT", "RESHAPE", "STACK"]

with open("$TABLE") as f:
    src = f.read()

# Extract arrays
rows = re.findall(r'\{([\d, ]+)\}', src)
if len(rows) < 9:
    print("  Could not parse gas table")
    exit(1)

print(f"  {'Op':<10}", end="")
for s in sizes:
    print(f"  N={s:>4}", end="")
print()
print("  " + "-" * 90)

for i, row in enumerate(rows[:9]):
    vals = [int(v.strip()) for v in row.split(',') if v.strip()]
    print(f"  {op_names[i]:<10}", end="")
    for j, s in enumerate(sizes):
        if j < len(vals):
            print(f"  {vals[j]:>6}", end="")
        else:
            print(f"  {'?':>6}", end="")
    print()

# Show extrapolation example
print()
print("  Extrapolation for N > 1024:")
for i, row in enumerate(rows[:9]):
    vals = [int(v.strip()) for v in row.split(',') if v.strip()]
    if len(vals) >= 11:
        g1024 = vals[10]
        g2048 = g1024 * 2048 // 1024
        print(f"    {op_names[i]}: N=2048 → {g2048} gas  (linear from N=1024={g1024})")
PYEOF

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${NC}"
