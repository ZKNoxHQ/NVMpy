#!/usr/bin/env bash
# gen_default_gas.sh — Generate precompile/vecop_gas_table.go with default 50+N values
# Called automatically by test scripts if vecop_gas_table.go is absent.
# Run `make calibrate` to replace with measured values.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$SCRIPT_DIR/precompile/vecop_gas_table.go"

[ -f "$OUT" ] && exit 0  # already exists, don't overwrite

cat > "$OUT" << 'GOEOF'
// vecop_gas_table.go — Default gas costs for VECOP operations (uncalibrated)
//
// Generated automatically. Run `make calibrate` to replace with measured values.
// Default formula: 50 + N

package vm

var vecopGasPerOp = [9][10]uint64{
	{54, 58, 66, 82, 114, 178, 306, 562, 1074}, // ADD
	{54, 58, 66, 82, 114, 178, 306, 562, 1074}, // SUB
	{54, 58, 66, 82, 114, 178, 306, 562, 1074}, // MUL
	{54, 58, 66, 82, 114, 178, 306, 562, 1074}, // DOT
	{54, 58, 66, 82, 114, 178, 306, 562, 1074}, // PERMUTE
	{54, 58, 66, 82, 114, 178, 306, 562, 1074}, // WHERE
	{54, 58, 66, 82, 114, 178, 306, 562, 1074}, // REPEAT
	{54, 58, 66, 82, 114, 178, 306, 562, 1074}, // RESHAPE
	{54, 58, 66, 82, 114, 178, 306, 562, 1074}, // STACK
}

var vecopGasCalibrated = false

func VecopLookupGas(op int, N int) uint64 {
	if op < 0 || op > 8 {
		return 50 + uint64(N)
	}
	if N >= 4 && N <= 1024 {
		idx := 0
		for v := N; v > 4; v >>= 1 {
			idx++
		}
		if idx < 9 {
			return vecopGasPerOp[op][idx]
		}
	}
	return vecopGasPerOp[op][8] * uint64(N) / 1024
}
GOEOF

echo "  Generated default vecop_gas_table.go (50+N, uncalibrated)"
