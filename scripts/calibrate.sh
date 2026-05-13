#!/usr/bin/env bash
# =============================================================================
# calibrate.sh — Benchmark VECOP, calibrate gas vs ecrecover, generate vecop_gas_table.go
# Usage: ./calibrate.sh [GETH_DIR]
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/nvmpy_env.sh"
GETH_DIR="${1:-$HOME/go-ethereum}"
VMDIR="$GETH_DIR/core/vm"
TMPDIR=$(mktemp -d /tmp/nvmpy-calib-XXXXXX)
trap "rm -rf $TMPDIR" EXIT

B='\033[1m'; G='\033[0;32m'; C='\033[0;36m'; NC='\033[0m'
ok()   { echo -e "  ${G}PASS${NC}  $*"; }
info() { echo -e "  ${C}  ..${NC}  $*"; }
die()  { echo -e "\033[0;31m ERR\033[0m  $*"; exit 1; }

[ -f "$VMDIR/evm.go" ] || die "Not a geth tree: $GETH_DIR"

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${NC}"
echo -e "${B}  NVMpy Gas Calibration${NC}"
echo -e "${B}═══════════════════════════════════════════════════════${NC}"

# ── Step 1: Copy files ────────────────────────────────────────────
echo ""
echo -e "${B}── Step 1 : Copy benchmark files ──${NC}"
bash "$SCRIPT_DIR/scripts/gen_default_gas.sh"
(cd "$GETH_DIR" && git checkout core/vm/gas_table.go 2>/dev/null) || true
for f in contracts_vecop.go contracts_vecop_run.go vecop_gas_table.go \
         contracts_vecop_bench_test.go contracts_vecop_cbench_test.go \
         contracts_vecop_ckernel.go contracts_vecop_test.go \
         precompile_fast.c precompile_fast.h; do
    [ -f "$SCRIPT_DIR/precompile/$f" ] && cp "$SCRIPT_DIR/precompile/$f" "$VMDIR/"
done
if [ -f "$VMDIR/vecop_avx2.c" ]; then
    cp "$SCRIPT_DIR/precompile/precompile_fast.c" "$VMDIR/vecop_avx2.c"
    cp "$SCRIPT_DIR/precompile/precompile_fast.h" "$VMDIR/vecop_avx2.h"
    sed -i 's/precompile_fast.h/vecop_avx2.h/' "$VMDIR/contracts_vecop_ckernel.go"
    rm -f "$VMDIR/precompile_fast.c" "$VMDIR/precompile_fast.h"
fi
ok "Files copied"

# ── Step 2: ecrecover reference ───────────────────────────────────
echo ""
echo -e "${B}── Step 2 : ecrecover benchmark ──${NC}"
cd "$GETH_DIR"
CGO_ENABLED=1 go test -run='^$' \
    -bench='BenchmarkPrecompiledEcrecover' -benchtime=1s -count=3 -cpu=1 \
    -tags "$VECOP_GO_TAGS" ./core/vm/ 2>&1 | tee "$TMPDIR/ec.txt" | grep "Benchmark"

EC_NS=$(grep "BenchmarkPrecompiled" "$TMPDIR/ec.txt" | awk '{print $3}' | sort -n | awk 'NR==2{print}')
[ -z "$EC_NS" ] && die "ecrecover benchmark failed"
echo "  Median: ${EC_NS} ns = 3000 gas"
ok "Reference: 1 gas = $(python3 -c "print(f'{float(${EC_NS})/3000:.2f}')") ns"

# ── Step 3: C/AVX2 kernel benchmarks ─────────────────────────────
echo ""
echo -e "${B}── Step 3 : Kernel benchmarks ──${NC}"
KERNEL="C/AVX2"
CGO_ENABLED=1 go test -run='^$' \
    -bench='BenchmarkCKernel' -benchtime=500ms -count=3 -cpu=1 \
    -tags "$VECOP_GO_TAGS" ./core/vm/ 2>&1 | tee "$TMPDIR/bench.txt" | grep "Benchmark" || true

if ! grep -q "BenchmarkCKernel" "$TMPDIR/bench.txt" 2>/dev/null; then
    info "C/AVX2 not available, using Go kernel"
    KERNEL="Go"
    CGO_ENABLED=1 go test -run='^$' \
        -bench='BenchmarkGoKernel' -benchtime=500ms -count=3 -cpu=1 \
        -tags "$VECOP_GO_TAGS" ./core/vm/ 2>&1 | tee "$TMPDIR/bench.txt" | grep "Benchmark" || true
fi
ok "$KERNEL kernel benchmarks complete"

# ── Step 4: Generate vecop_gas_table.go ─────────────────────────────────
echo ""
echo -e "${B}── Step 4 : Generate vecop_gas_table.go ──${NC}"

python3 << PYEOF
import re, os
from math import ceil

ec_ns = float("$EC_NS")
gas_per_ns = 3000.0 / ec_ns
kernel = "$KERNEL"

ops = {"Add": 0, "Sub": 1, "Mul": 2, "Dot": 3, "Permute": 4, "Where": 5, "Reshape": 7, "Rep": 6, "Stack": 8}
sizes = [4, 8, 16, 32, 64, 128, 256, 512, 1024]
op_names = ["ADD", "SUB", "MUL", "DOT", "PERMUTE", "WHERE", "REPEAT", "RESHAPE", "STACK"]

results = {}
with open("$TMPDIR/bench.txt") as f:
    for line in f:
        m = re.search(r'Kernel(\w+)/N=(\d+)', line)
        if not m: continue
        m2 = re.search(r'(\d+\.?\d*)\s+ns/op', line)
        if not m2: continue
        key = (m.group(1), int(m.group(2)))
        results.setdefault(key, []).append(float(m2.group(1)))

table = {}
for (op_name, size), ns_list in results.items():
    ns_list.sort()
    gas = max(1, int(ceil(ns_list[len(ns_list)//2] * gas_per_ns)))
    for name, idx in ops.items():
        if op_name.startswith(name):
            table.setdefault(idx, {})[size] = gas
            break

for op in range(9):
    table.setdefault(op, {})
    for s in sizes:
        if s not in table[op]:
            table[op][s] = 50 + s

# Print table
print(f"\n  ecrecover={ec_ns:.0f}ns  1 gas={1/gas_per_ns:.2f}ns  kernel={kernel}")
print(f"\n  {'Op':<10}", end="")
for s in sizes: print(f"  N={s:>4}", end="")
print()
print("  " + "-" * 90)
for op in range(9):
    print(f"  {op_names[op]:<10}", end="")
    for s in sizes: print(f"  {table[op].get(s, 0):>6}", end="")
    print()

# Generate Go source
go_src = f'''// vecop_gas_table.go — Calibrated gas costs for VECOP operations
//
// AUTO-GENERATED by \x60make calibrate\x60. Do not edit manually.
// Kernel: {kernel} | ecrecover: {ec_ns:.0f} ns = 3000 gas | 1 gas = {1/gas_per_ns:.2f} ns

package vm

var vecopGasPerOp = [9][10]uint64{{
'''
for op in range(9):
    vals = ", ".join(str(table[op].get(s, 50+s)) for s in sizes)
    go_src += f'\t{{{vals}}}, // {op_names[op]}\n'
go_src += '''}

var vecopGasCalibrated = true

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
'''

for path in ["$SCRIPT_DIR/precompile/vecop_gas_table.go", "$VMDIR/vecop_gas_table.go"]:
    with open(path, 'w') as f:
        f.write(go_src)
    print(f"  Written: {path}")
PYEOF

ok "vecop_gas_table.go generated"

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${NC}"
echo -e "${B}  Calibration complete. Rebuild geth to apply.${NC}"
echo -e "${B}═══════════════════════════════════════════════════════${NC}"
