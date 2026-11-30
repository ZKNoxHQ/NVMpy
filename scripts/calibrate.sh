#!/usr/bin/env bash
# =============================================================================
# calibrate.sh — Benchmark the complete VECOP Run, calibrate gas against
#                ecrecover, generate precompile/vecop_gas_table.go
# Usage: ./calibrate.sh [GETH_DIR]
#
# Each build is measured against the ecrecover of the same build (ADR-011):
#   C       cgo, VECOP C/AVX2 kernel     vs ecrecover on libsecp256k1 (C)
#   pure Go CGO_ENABLED=0, VECOP Go kernel vs ecrecover on geth's pure Go
#           secp256k1 (decred)
# gas(op, N) = ceil(3000 * max(t_C / t_ecrecover_C, t_Go / t_ecrecover_Go)),
# t = median time of BenchmarkVecopRun (worst-case input, complete Run: checks,
# decode, gather, kernel, encode). Without AVX2 only the pure Go pair is used.
# The table also goes into eips/eip-nvmpy.md between the gas-table markers.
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
die()  { echo -e "\033[0;31m ERR\033[0m  $*" >&2; exit 1; }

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

# go test output goes to a log; on failure its tail is shown (set -e alone would
# stop the script without a word)
run_go() {  # run_go LOG CGO TAGS ARGS...
    local log=$1 cgo=$2 tags=$3; shift 3
    CGO_ENABLED=$cgo go test "$@" -tags "$tags" ./core/vm/ > "$log" 2>&1 \
        || { tail -30 "$log" >&2; die "go test $* failed (CGO_ENABLED=$cgo, tags: $tags)"; }
}
samples() {  # samples LOG LABEL
    local n
    n=$(grep -c "ns/op" "$1" || true)
    [ "$n" -gt 0 ] || { tail -30 "$1" >&2; die "no $2 benchmark sample"; }
    echo "    $n $2 samples"
}
ecrecover() {  # ecrecover LOG CGO TAGS -> median ns/op of 3 runs on stdout
    run_go "$1" "$2" "$3" -run='^$' -bench='BenchmarkPrecompiledEcrecover' -benchtime=1s -count=3 -cpu=1
    grep "BenchmarkPrecompiled" "$1" | sed 's/^/    /' >&2
    grep "BenchmarkPrecompiled" "$1" | awk '{print $3}' | sort -n | awk 'NR==2{print}'
}

# ── Step 2: C build (cgo): ecrecover on libsecp256k1, VECOP C/AVX2 kernel ──
echo ""
echo -e "${B}── Step 2 : C build (cgo) ──${NC}"
EC_C=""
if [ "$HAS_AVX2" = 1 ]; then
    EC_C=$(ecrecover "$TMPDIR/ec_c.txt" 1 "$VECOP_GO_TAGS")
    [ -n "$EC_C" ] || die "ecrecover benchmark (libsecp256k1) failed"
    ok "ecrecover, libsecp256k1: $EC_C ns"
    run_go "$TMPDIR/test_avx2.txt" 1 "$VECOP_GO_TAGS" -count=1 -run='TestVecOp'
    tail -1 "$TMPDIR/test_avx2.txt"
    run_go "$TMPDIR/run_avx2.txt" 1 "$VECOP_GO_TAGS" -run='^$' -bench='BenchmarkVecopRun' -benchtime=500ms -count=3 -cpu=1
    samples "$TMPDIR/run_avx2.txt" "C/AVX2"
else
    info "no AVX2: the pure Go pair alone sets the table"
fi

# ── Step 3: pure Go build (CGO_ENABLED=0): ecrecover on decred, Go kernel ──
echo ""
echo -e "${B}── Step 3 : pure Go build (CGO_ENABLED=0) ──${NC}"
# Without cgo no Go file of core/vm may import "C" and no C file may stay there.
[ -f "$VMDIR/contracts_vecop_ckernel.go" ] \
    && mv "$VMDIR/contracts_vecop_ckernel.go" "$TMPDIR/parked_contracts_vecop_ckernel.go"
[ -f "$VMDIR/contracts_vecop_diff_test.go" ] \
    && mv "$VMDIR/contracts_vecop_diff_test.go" "$TMPDIR/parked_contracts_vecop_diff_test.go"
CGO_USERS=$(grep -l '^import "C"' "$VMDIR"/*.go 2>/dev/null | xargs -r -n1 basename | tr '\n' ' ' || true)
[ -z "$CGO_USERS" ] || die "cgo still used in core/vm by: $CGO_USERS(no pure Go build possible)"
for f in vecop_avx2.c vecop_avx2.h; do
    [ -f "$VMDIR/$f" ] && mv "$VMDIR/$f" "$TMPDIR/parked_$f"
done
EC_GO=$(ecrecover "$TMPDIR/ec_go.txt" 0 "$PURE_TAGS")
[ -n "$EC_GO" ] || die "ecrecover benchmark (pure Go) failed"
ok "ecrecover, pure Go secp256k1: $EC_GO ns"
run_go "$TMPDIR/test_go.txt" 0 "$PURE_TAGS" -count=1 -run='TestVecOp'
tail -1 "$TMPDIR/test_go.txt"
run_go "$TMPDIR/run_go.txt" 0 "$PURE_TAGS" -run='^$' -bench='BenchmarkVecopRun' -benchtime=500ms -count=3 -cpu=1
samples "$TMPDIR/run_go.txt" "pure Go"
restore_c
ok "Run benchmarks complete"

# ── Step 4: Generate vecop_gas_table.go (and the EIP table) ──────────────
echo ""
echo -e "${B}── Step 4 : Generate vecop_gas_table.go ──${NC}"
python3 - "${EC_C:-0}" "$EC_GO" "$TMPDIR" "$SCRIPT_DIR/precompile/vecop_gas_table.go" "$SCRIPT_DIR/eips/eip-nvmpy.md" << 'PYEOF'
import re, sys, os, statistics, datetime
from math import ceil
ec_c, ec_go, tmp, out, eip = float(sys.argv[1]), float(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5]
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

go, cc = load(f"{tmp}/run_go.txt"), load(f"{tmp}/run_avx2.txt")
table, src = {}, {}
for op in names:
    row, who = [], []
    for k in range(11):
        N = 1 << k
        if (op, N) not in go or (cc and (op, N) not in cc):
            sys.exit(f"missing benchmark {op} N={N}")
        g = 3000.0 * go[(op, N)] / ec_go
        c = 3000.0 * cc[(op, N)] / ec_c if cc else 0.0
        row.append(max(1, ceil(max(g, c))))
        who.append("C" if c > g else "G")
    for k in range(1, 11):          # non-decreasing in N
        row[k] = max(row[k], row[k - 1])
    table[op], src[op] = row, who

anchor = (f"ecrecover libsecp256k1 {ec_c:.0f} ns, pure Go {ec_go:.0f} ns" if cc
          else f"ecrecover pure Go {ec_go:.0f} ns (no AVX2 build)")
print(f"\n  {anchor} = 3000 gas each")
print("  " + f"{'Op':<9}" + "".join(f"{'N='+str(1<<k):>8}" for k in range(11)))
for op in names:
    print("  " + f"{op:<9}" + "".join(f"{g:>8}" for g in table[op]))
if cc:
    print("  build that sets the entry (C = C/AVX2 vs libsecp256k1, G = pure Go vs pure Go):")
    for op in names:
        print("  " + f"{op:<9}" + "".join(f"{w:>8}" for w in src[op]))

rows = "\n".join("\t{%s}, // %s" % (", ".join(map(str, table[op])), op) for op in names)
open(out, "w").write(f"""// vecop_gas_table.go -- gas of one VECOP call (complete Run), N = 2^0 .. 2^10
//
// AUTO-GENERATED by `make calibrate` (scripts/calibrate.sh). Do not edit manually.
// Columns: N = 1, 2, 4, ..., 1024. Above 1024, VecopLookupGas extrapolates linearly.
// Each build against the ecrecover of the same build (BenchmarkVecopRun worst case):
//   gas = ceil(3000 * max(t_C / t_ecrecover_C, t_Go / t_ecrecover_Go))
// {anchor}

package vm

var vecopGasPerOp = [9][11]uint64{{
{rows}
}}
""")

if os.path.exists(eip):
    s = open(eip).read()
    b, e = "<!-- gas-table:begin -->", "<!-- gas-table:end -->"
    if b in s and e in s:
        md = "| Op | " + " | ".join(f"N={1 << k}" for k in range(11)) + " |\n"
        md += "|---|" + "---|" * 11 + "\n"
        md += "\n".join(f"| {op} | " + " | ".join(map(str, table[op])) + " |" for op in names)
        day = datetime.date.today().isoformat()
        cpu = next((l.split(":", 1)[1].strip() for l in open("/proc/cpuinfo") if l.startswith("model name")), "unknown CPU")
        ref = (f"{ec_c:,.0f} ns with libsecp256k1, {ec_go:,.0f} ns with the pure Go secp256k1" if cc
               else f"{ec_go:,.0f} ns with the pure Go secp256k1 (no AVX2 build)")
        txt = (f"{b}\nValues of {day} (`make calibrate` on {cpu}, `precompile/vecop_gas_table.go`); "
               f"ecrecover = 3000 gas, measured at {ref}:\n\n{md}\n{e}")
        s = s[:s.index(b)] + txt + s[s.index(e) + len(e):]
        open(eip, "w").write(s)
        print("  eips/eip-nvmpy.md: gas table updated")
PYEOF

command -v gofmt >/dev/null && gofmt -w "$SCRIPT_DIR/precompile/vecop_gas_table.go"
cp "$SCRIPT_DIR/precompile/vecop_gas_table.go" "$VMDIR/"
ok "vecop_gas_table.go generated"

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${NC}"
echo -e "${B}  Calibration complete. Rebuild geth to apply.${NC}"
echo -e "${B}═══════════════════════════════════════════════════════${NC}"
