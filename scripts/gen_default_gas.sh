#!/usr/bin/env bash
# gen_default_gas.sh — Generate precompile/vecop_gas_table.go with default 50+N values
# Called automatically by test scripts if vecop_gas_table.go is absent.
# Run `make calibrate` to replace with measured values.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$SCRIPT_DIR/precompile/vecop_gas_table.go"

[ -f "$OUT" ] && exit 0  # already exists, don't overwrite

cat > "$OUT" << 'GOEOF'
// vecop_gas_table.go -- Default gas costs for VECOP operations (uncalibrated)
//
// Generated automatically. Run `make calibrate` to replace with measured values.
// Columns: N = 1, 2, 4, ..., 1024 (default 50 + N). Lookup: VecopLookupGas
// in contracts_vecop.go.

package vm

var vecopGasPerOp = [9][11]uint64{
	{51, 52, 54, 58, 66, 82, 114, 178, 306, 562, 1074}, // ADD
	{51, 52, 54, 58, 66, 82, 114, 178, 306, 562, 1074}, // SUB
	{51, 52, 54, 58, 66, 82, 114, 178, 306, 562, 1074}, // MUL
	{51, 52, 54, 58, 66, 82, 114, 178, 306, 562, 1074}, // DOT
	{51, 52, 54, 58, 66, 82, 114, 178, 306, 562, 1074}, // PERMUTE
	{51, 52, 54, 58, 66, 82, 114, 178, 306, 562, 1074}, // WHERE
	{51, 52, 54, 58, 66, 82, 114, 178, 306, 562, 1074}, // REPEAT
	{51, 52, 54, 58, 66, 82, 114, 178, 306, 562, 1074}, // RESHAPE
	{51, 52, 54, 58, 66, 82, 114, 178, 306, 562, 1074}, // STACK
}
GOEOF

echo "  Generated default vecop_gas_table.go (50+N, uncalibrated)"
