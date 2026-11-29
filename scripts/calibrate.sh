#!/usr/bin/env bash
# =============================================================================
# calibrate.sh — Benchmark the complete VECOP Run, calibrate gas against
#                ecrecover, generate precompile/vecop_gas_table.go
# Usage: ./calibrate.sh [GETH_DIR]
#
# Gas of (op, N) = ceil(t * 3000 / t_ecrecover) where t is the median time of
# BenchmarkVecopRun (worst-case input, see contracts_vecop_run_bench_test.go)
# on the SLOWER of the two builds: pure Go, and C/AVX2 when available.
# The time covers the whole Run (checks, decode, gather, kernel, encode).
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/nvmpy_env.sh"
GETH_DIR="${1:-$HOME/go-ethereum}"
VMDIR="$GETH_DIR/core/vm"
TMPDIR=$(mktemp -d /tmp/nvmpy-calib-XXXXXX)
trap 'restore_c; rm -rf "$TMPDIR"' EXIT

B='\033[1m'; G='\033[0;32m'; C='\033[0;36m'; NC='\033[0m'
ok()   { echo -e "  ${G}PASS${NC}  $*"; }
info() { echo -e "  ${C}  ..${NC}  $*"; }
die()  { echo -e "\033[0;31m ERR\033[0m  $*"; exit 1; }

[ -f "$VMDIR/evm.go" ] || die "Not a geth tree: $GETH_DIR"

PURE_TAGS=$(echo "$VECOP_GO_TAGS" | sed 's/,*vecop_avx2//')
HAS_AVX2=0
echo "$VECOP_GO_TAGS" | grep -q vecop_avx2 && HAS_AVX2=1

# C files are parked here during the pure Go run
restore_c() {
    for f in vecop_avx2.c vecop_avx2.h contracts_vecop_ckernel.go contracts_vecop_diff_test.go; do
        [ -f "$TMPDIR/parked_$f" ] && mv "$TMPDIR/parked_$f" "$VMDIR/$f"
    done
    return 0
}

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${NC}"
echo -e "${B}  NVMpy Gas Calibration (complete Run)${NC}"
echo -e "${B}═══════════════════════════════════════════════════════${NC}"

# ── Step 1: Copy files ────────────────────────────────────────────
echo ""
echo -e "${B}── Step 1 : Copy precompile and benchmark files ──${NC}"
bash "$SCRIPT_DIR/scripts/gen_default_gas.sh"
(cd "$GETH_DIR" && git checkout core/vm/gas_table.go 2>/dev/null) || true
for f in contracts_vecop.go contracts_vecop_run.go contracts_vecop_run_avx2.go vecop_gas_table.go; do
    cp "$SCRIPT_DIR/precompile/$f" "$VMDIR/"
done
for f in contracts_vecop_run_bench_test.go contracts_vecop_spec_test.go contracts_vecop_exec_test.go; do
    cp "$SCRIPT_DIR/precompile/tests/$f" "$VMDIR/"
done
rm -f "$VMDIR/precompile_fast.c" "$VMDIR/precompile_fast.h"
if [ "$HAS_AVX2" = 1 ]; then
    cp "$SCRIPT_DIR/precompile/precompile_fast.c" "$VMDIR/vecop_avx2.c"
    cp "$SCRIPT_DIR/precompile/precompile_fast.h" "$VMDIR/vecop_avx2.h"
    cp "$SCRIPT_DIR/precompile/contracts_vecop_ckernel.go" "$VMDIR/"
    cp "$SCRIPT_DIR/precompile/tests/contracts_vecop_diff_test.go" "$VMDIR/"
fi
# Opcode integrated earlier: refresh its handler so that core/vm builds against
# the current VECOP core (same function names in the jump table entry).
if [ -f "$VMDIR/instructions_vecop.go" ]; then
    cp "$SCRIPT_DIR/opcode/instructions_vecop.go" "$VMDIR/"
    info "Opcode handler refreshed (instructions_vecop.go)"
fi
ok "Files copied (AVX2: $HAS_AVX2)"

cd "$GETH_DIR"

# ── Step 2: ecrecover reference ───────────────────────────────────
echo ""
echo -e "${B}── Step 2 : ecrecover benchmark ──${NC}"
CGO_ENABLED=1 go test -run='^$' \
    -bench='BenchmarkPrecompiledEcrecover' -benchtime=1s -count=3 -cpu=1 \
    -tags "$VECOP_GO_TAGS" ./core/vm/ 2>&1 | tee "$TMPDIR/ec.txt" | grep "Benchmark"
EC_NS=$(grep "BenchmarkPrecompiled" "$TMPDIR/ec.txt" | awk '{print $3}' | sort -n | awk 'NR==2{print}')
[ -z "$EC_NS" ] && die "ecrecover benchmark failed"
ok "Reference: 1 gas = $(python3 -c "print(f'{float(${EC_NS})/3000:.2f}')") ns"

# ── Step 3: tests, then Run benchmarks on both builds ─────────────
echo ""
echo -e "${B}── Step 3 : VECOP tests and Run benchmarks ──${NC}"
# go test output goes to a log; on failure its tail is shown (set -e alone would
# stop the script without a word)
run_go() {  # run_go LOG TAGS ARGS...
    local log=$1 tags=$2; shift 2
    CGO_ENABLED=1 go test "$@" -tags "$tags" ./core/vm/ > "$log" 2>&1 \
        || { tail -30 "$log"; die "go test $* failed (tags: $tags)"; }
}
samples() {  # samples LOG LABEL
    local n
    n=$(grep -c "ns/op" "$1" || true)
    [ "$n" -gt 0 ] || { tail -30 "$1"; die "no $2 benchmark sample"; }
    echo "    $n $2 samples"
}
if [ "$HAS_AVX2" = 1 ]; then
    run_go "$TMPDIR/test_avx2.txt" "$VECOP_GO_TAGS" -count=1 -run='TestVecOp'
    tail -1 "$TMPDIR/test_avx2.txt"
    run_go "$TMPDIR/run_avx2.txt" "$VECOP_GO_TAGS" -run='^$' -bench='BenchmarkVecopRun' -benchtime=500ms -count=3 -cpu=1
    samples "$TMPDIR/run_avx2.txt" AVX2
    mv "$VMDIR/contracts_vecop_ckernel.go" "$TMPDIR/parked_contracts_vecop_ckernel.go"
    [ -f "$VMDIR/contracts_vecop_diff_test.go" ] \
        && mv "$VMDIR/contracts_vecop_diff_test.go" "$TMPDIR/parked_contracts_vecop_diff_test.go"
    # The C files can only leave core/vm if no other Go file there uses cgo
    # (the VECOP opcode did up to v0.2.1). With the C files left in place the
    # precompile still runs its Go kernel, since contracts_vecop_run.go is
    # selected by the tags without vecop_avx2. No match is the normal case
    # since v0.3.0: grep then exits with 1, hence the || true.
    CGO_USERS=$(grep -l '^import "C"' "$VMDIR"/*.go 2>/dev/null | xargs -r -n1 basename | tr '\n' ' ' || true)
    if [ -z "$CGO_USERS" ]; then
        for f in vecop_avx2.c vecop_avx2.h; do
            mv "$VMDIR/$f" "$TMPDIR/parked_$f"
        done
    else
        info "cgo still used by: $CGO_USERS(C kernel kept, precompile on its Go kernel)"
    fi
fi
run_go "$TMPDIR/test_go.txt" "$PURE_TAGS" -count=1 -run='TestVecOp'
tail -1 "$TMPDIR/test_go.txt"
run_go "$TMPDIR/run_go.txt" "$PURE_TAGS" -run='^$' -bench='BenchmarkVecopRun' -benchtime=500ms -count=3 -cpu=1
samples "$TMPDIR/run_go.txt" "pure Go"
restore_c
ok "Run benchmarks complete"

# ── Step 4: Generate vecop_gas_table.go ───────────────────────────
echo ""
echo -e "${B}── Step 4 : Generate vecop_gas_table.go ──${NC}"
python3 - "$EC_NS" "$TMPDIR" "$SCRIPT_DIR/precompile/vecop_gas_table.go" << 'PYEOF'
import re, sys, os, statistics
from math import ceil
ec_ns, tmp, out = float(sys.argv[1]), sys.argv[2], sys.argv[3]
gas_per_ns = 3000.0 / ec_ns
names = ["ADD", "SUB", "MUL", "DOT", "PERMUTE", "WHERE", "REPEAT", "RESHAPE", "STACK"]

def load(path):
    d = {}
    if not os.path.exists(path):
        return d
    for line in open(path):
        m = re.search(r'VecopRun/OP=(\w+)/N=(\d+)\S*\s+\d+\s+([\d.]+)\s+ns/op', line)
        if m:
            d.setdefault((m.group(1), int(m.group(2))), []).append(float(m.group(3)))
    return {k: statistics.median(v) for k, v in d.items()}

go, avx = load(f"{tmp}/run_go.txt"), load(f"{tmp}/run_avx2.txt")
table = {}
for op in names:
    row = []
    for k in range(11):
        N = 1 << k
        t = max(go.get((op, N), 0.0), avx.get((op, N), 0.0))
        if t == 0.0:
            sys.exit(f"missing benchmark {op} N={N}")
        row.append(max(1, ceil(t * gas_per_ns)))
    for k in range(1, 11):          # non-decreasing in N
        row[k] = max(row[k], row[k - 1])
    table[op] = row

print(f"\n  ecrecover={ec_ns:.0f} ns  1 gas={1/gas_per_ns:.2f} ns  builds: Go{' + AVX2' if avx else ''}")
print("  " + f"{'Op':<9}" + "".join(f"{'N='+str(1<<k):>8}" for k in range(11)))
for op in names:
    print("  " + f"{op:<9}" + "".join(f"{g:>8}" for g in table[op]))

rows = "\n".join("\t{%s}, // %s" % (", ".join(map(str, table[op])), op) for op in names)
open(out, "w").write(f"""// vecop_gas_table.go -- gas of one VECOP call (complete Run), N = 2^0 .. 2^10
//
// AUTO-GENERATED by `make calibrate` (scripts/calibrate.sh). Do not edit manually.
// Columns: N = 1, 2, 4, ..., 1024. Above 1024, VecopLookupGas extrapolates linearly.
// BenchmarkVecopRun worst case, max of pure Go{' and C/AVX2' if avx else ''} builds.
// ecrecover: {ec_ns:.0f} ns = 3000 gas | 1 gas = {1/gas_per_ns:.2f} ns

package vm

var vecopGasPerOp = [9][11]uint64{{
{rows}
}}
""")
PYEOF

command -v gofmt >/dev/null && gofmt -w "$SCRIPT_DIR/precompile/vecop_gas_table.go"
cp "$SCRIPT_DIR/precompile/vecop_gas_table.go" "$VMDIR/"
ok "vecop_gas_table.go generated"

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${NC}"
echo -e "${B}  Calibration complete. Rebuild geth to apply.${NC}"
echo -e "${B}═══════════════════════════════════════════════════════${NC}"
