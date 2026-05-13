#!/usr/bin/env bash
# =============================================================================
# benchmark.sh — VECOP calibration: Go kernel vs C/AVX2 kernel vs full Run
#
# Reference: ecrecover (3000 gas) sets the ns→gas conversion ratio.
#
# 3 benchmark families:
#   GoKernel* = pure Go kernel (no parsing, no encode/decode)
#   CKernel*  = C/AVX2 kernel via CGO (no parsing, no encode/decode)
#   Run*      = full precompile: parsing + Go kernel + BE encode
#
# Usage:  ./benchmark.sh [GETH_DIR]
# Run from NVMpy/ root.
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/nvmpy_env.sh"
GETH_DIR="${1:-$HOME/go-ethereum}"
VMDIR="$GETH_DIR/core/vm"
BENCH_COUNT=3
BENCH_TIME="500ms"

BOLD='\033[1m'; GREEN='\033[0;32m'; CYAN='\033[0;36m'; RED='\033[0;31m'; NC='\033[0m'
ok()   { echo -e "${GREEN}  OK${NC}  $*"; }
info() { echo -e "${CYAN}  ..${NC}  $*"; }
die()  { echo -e "${RED} ERR${NC}  $*"; exit 1; }

echo ""
echo -e "${BOLD}═══════════════════════════════════════════════════════${NC}"
echo -e "${BOLD}  NVMpy VECOP — Kernel Calibration Benchmark${NC}"
echo -e "${BOLD}═══════════════════════════════════════════════════════${NC}"
echo ""

[ -f "$VMDIR/evm.go" ] || die "Not a geth tree: $GETH_DIR"

# ── Step 1: Copy all files ──────────────────────────────────────
echo -e "${BOLD}── Step 1 : Copy precompile + C kernel + bench files ──${NC}"

# Go files
cp "$SCRIPT_DIR/precompile/contracts_vecop.go"            "$VMDIR/"
cp "$SCRIPT_DIR/precompile/contracts_vecop_run.go"        "$VMDIR/"
cp "$SCRIPT_DIR/precompile/contracts_vecop_run_avx2.go"   "$VMDIR/"
rm -f "$VMDIR/contracts_vecop_cgo.go"
cp "$SCRIPT_DIR/precompile/tests/contracts_vecop_test.go"       "$VMDIR/"
cp "$SCRIPT_DIR/precompile/tests/contracts_vecop_bench_test.go" "$VMDIR/"

# C/AVX2 kernel — ensure exactly ONE .c with the symbols
cp "$SCRIPT_DIR/precompile/contracts_vecop_ckernel.go"    "$VMDIR/"
if [ -f "$VMDIR/vecop_avx2.c" ]; then
    # Opcode path uses vecop_avx2.c — update it, DON'T add precompile_fast.c
    cp "$SCRIPT_DIR/precompile/precompile_fast.c" "$VMDIR/vecop_avx2.c"
    cp "$SCRIPT_DIR/precompile/precompile_fast.h" "$VMDIR/vecop_avx2.h"
    # Patch wrapper to include vecop_avx2.h instead of precompile_fast.h
    sed -i 's/precompile_fast\.h/vecop_avx2.h/' "$VMDIR/contracts_vecop_ckernel.go"
    rm -f "$VMDIR/precompile_fast.c" "$VMDIR/precompile_fast.h"
    info "Updated vecop_avx2.c/h, patched wrapper include"
else
    cp "$SCRIPT_DIR/precompile/precompile_fast.c" "$VMDIR/vecop_avx2.c"
    cp "$SCRIPT_DIR/precompile/precompile_fast.h" "$VMDIR/vecop_avx2.h"
    info "Installed precompile_fast.c/h"
fi

# CGO benchmark file (calls Go wrappers, no import "C")
cp "$SCRIPT_DIR/precompile/tests/contracts_vecop_cbench_test.go" "$VMDIR/"

ok "Files copied (Go + C kernel + bench tests)"

cd "$GETH_DIR"
BENCH_OUT="$SCRIPT_DIR/bench_results.txt"
> "$BENCH_OUT"

# ── Step 2: ecrecover reference ─────────────────────────────────
echo ""
echo -e "${BOLD}── Step 2 : ecrecover reference (3000 gas) ──${NC}"

CGO_ENABLED=1 go test -run='^$' \
    -bench='BenchmarkRefEcrecover' \
    -benchtime="$BENCH_TIME" -count="$BENCH_COUNT" \
    -cpu=1 \
    -tags "$VECOP_GO_TAGS" \
    ./core/vm/ 2>&1 | tee "$BENCH_OUT"

EC_NS=$(python3 -c "
import re
vals = []
with open('$BENCH_OUT') as f:
    for line in f:
        m = re.match(r'BenchmarkRefEcrecover\S*\s+\d+\s+([\d.]+)\s+ns/op', line)
        if m: vals.append(float(m.group(1)))
vals.sort()
if vals: print(f'{vals[len(vals)//2]:.1f}')
else: print('0')
")

if [ "$EC_NS" = "0" ] || [ -z "$EC_NS" ]; then
    die "ecrecover benchmark failed"
fi

NS_PER_GAS=$(python3 -c "print(f'{$EC_NS / 3000:.4f}')")
GAS_PER_NS=$(python3 -c "print(f'{3000.0 / $EC_NS:.6f}')")
echo ""
echo -e "  ${GREEN}ecrecover: ${EC_NS} ns = 3000 gas${NC}"
echo -e "  ${GREEN}→ 1 gas = ${NS_PER_GAS} ns   |   1 ns = ${GAS_PER_NS} gas${NC}"
echo ""

# ── Step 3: All VECOP benchmarks ────────────────────────────────
echo -e "${BOLD}── Step 3 : VECOP benchmarks (Go + C/AVX2 + Run) ──${NC}"
info "Running all ops × all sizes × 3 families..."
echo ""

CGO_ENABLED=1 go test -run='^$' \
    -bench='BenchmarkGoKernel|BenchmarkCKernel|BenchmarkRun' \
    -benchtime="$BENCH_TIME" -count="$BENCH_COUNT" \
    -cpu=1 \
    -tags "$VECOP_GO_TAGS" \
    ./core/vm/ 2>&1 | tee -a "$BENCH_OUT"

ok "Benchmarks done"

# ── Step 4: Parse & display ─────────────────────────────────────
echo ""
echo -e "${BOLD}── Step 4 : Calibrated results ──${NC}"
echo ""

export SCRIPT_DIR EC_NS GAS_PER_NS
python3 << 'PYEOF'
import re, os

def parse_bench(filename):
    results = {}
    with open(filename) as f:
        for line in f:
            m = re.match(r'^(Benchmark\S+)\s+\d+\s+([\d.]+)\s+ns/op', line)
            if m:
                results.setdefault(m.group(1), []).append(float(m.group(2)))
    return {k: sorted(v)[len(v)//2] for k, v in results.items()}

script_dir = os.environ['SCRIPT_DIR']
ec_ns = float(os.environ['EC_NS'])
gpns = float(os.environ['GAS_PER_NS'])

data = parse_bench(f'{script_dir}/bench_results.txt')

def get(prefix, op, n, k=None):
    if k is not None:
        key = f"Benchmark{prefix}Repeat/N={n}/K={k}"
    else:
        key = f"Benchmark{prefix}{op}/N={n}"
    return data.get(key)

def gas(ns):
    return ns * gpns if ns else None

def fmt_cell(ns, w=12):
    if ns is None:
        return f"{'---':>{w}s}"
    g = gas(ns)
    return f"{ns:5.0f}({g:4.0f})"

ops = ['Add', 'Sub', 'Mul', 'Dot', 'Permute', 'Where']
sizes = [4, 8, 16, 32, 64, 128, 256, 512, 1024]

# ═══════════════════════════════════════════════════════════════
print(f"  Reference: ecrecover = {ec_ns:.0f} ns = 3000 gas  →  1 gas = {ec_ns/3000:.2f} ns")
print()

# ═══════════════════════════════════════════════════════════════
#  For each op: 3 rows (Go / C / Run) across all sizes
# ═══════════════════════════════════════════════════════════════

w = 12
hdr = f"  {'Op':10s}{'kernel':>8s}"
for n in sizes:
    hdr += f"{'N='+str(n):>{w}s}"
print(hdr)
print("  " + "─" * (18 + w * len(sizes)))

for op in ops:
    # Go kernel
    row = f"  {op:10s}{'Go':>8s}"
    for n in sizes:
        row += fmt_cell(get('GoKernel', op, n))
    print(row)

    # C kernel
    row = f"  {'':10s}{'C/AVX2':>8s}"
    for n in sizes:
        row += fmt_cell(get('CKernel', op, n))
    print(row)

    # Full Run
    row = f"  {'':10s}{'Run':>8s}"
    for n in sizes:
        row += fmt_cell(get('Run', op, n))
    print(row)

    # Speedup Go/C at N=512
    go512 = get('GoKernel', op, 512)
    c512 = get('CKernel', op, 512)
    run512 = get('Run', op, 512)
    extra = "  "
    if go512 and c512 and c512 > 0:
        extra += f"Go/C @512: {go512/c512:.1f}×"
    if go512 and run512:
        extra += f"  Run overhead: {run512 - go512:.0f} ns"
    print(extra)
    print()

# Repeat
for k in [2, 64]:
    op_name = f"Rep K={k}"
    row = f"  {op_name:10s}{'Go':>8s}"
    for n in sizes:
        if k > n:
            row += fmt_cell(None)
        else:
            row += fmt_cell(get('GoKernel', 'Repeat', n, k))
    print(row)

    row = f"  {'':10s}{'C/AVX2':>8s}"
    for n in sizes:
        if k > n:
            row += fmt_cell(None)
        else:
            row += fmt_cell(get('CKernel', 'Repeat', n, k))
    print(row)

    row = f"  {'':10s}{'Run':>8s}"
    for n in sizes:
        if k > n:
            row += fmt_cell(None)
        else:
            row += fmt_cell(get('Run', 'Repeat', n, k))
    print(row)
    print()

# ═══════════════════════════════════════════════════════════════
#  Gas formula from C kernel (the actual execution cost)
# ═══════════════════════════════════════════════════════════════

print()
print("  GAS FORMULA (from C/AVX2 kernel):  gas(N) = base + slope × N")
print()
print(f"  {'Op':10s} {'base_gas':>10s} {'slope/N':>10s} {'formula':>25s} {'@512':>8s} {'current':>8s}")
print("  " + "─" * 80)

all_ops = ops + ['Rep K=2', 'Rep K=64']
for op_label in all_ops:
    vals = {}
    for n in sizes:
        if op_label.startswith('Rep'):
            k = int(op_label.split('=')[1])
            if k > n: continue
            v = get('CKernel', 'Repeat', n, k)
        else:
            v = get('CKernel', op_label, n)
        if v: vals[n] = v

    ns = sorted(vals.keys())
    if len(ns) >= 2:
        n1, n2 = ns[0], ns[-1]
        slope_ns = (vals[n2] - vals[n1]) / (n2 - n1)
        base_ns = vals[n1] - slope_ns * n1
        base_g = gas(max(0, base_ns))
        slope_g = gas(slope_ns)
        at512 = base_g + slope_g * 512
        current = 50 + 512
        print(f"  {op_label:10s} {base_g:10.1f} {slope_g:10.3f}   gas = {base_g:.0f} + {slope_g:.3f}×N        {at512:6.0f}    {current:>5d}")

print()
print(f"  Current formula: gas = 50 + 1×N = {50+512} @N=512")
print()

PYEOF

echo ""
echo -e "${BOLD}═══════════════════════════════════════════════════════${NC}"
echo -e "${BOLD}  Raw data: bench_results.txt${NC}"
echo -e "${BOLD}═══════════════════════════════════════════════════════${NC}"
echo ""
