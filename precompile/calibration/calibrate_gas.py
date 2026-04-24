#!/usr/bin/env python3
"""
calibrate_gas.py -- Derive VECOP gas constants anchored on ecrecover.

Methodology:
  1. Establish gas/ns ratio from ecrecover (3000 gas / measured ns).
     ecrecover is THE canonical EVM precompile reference.
  2. Linear regression per (impl, op): ns = base_ns + slope * N
  3. Pick SLOWEST op (highest ns at N=1024) as worst-case for pricing.
     A multi-op precompile must be priced for the most expensive path.
  4. Convert: gas = ns * ratio * margin.

Usage:
  python3 calibrate_gas.py vecop_calib.txt --ecrecover-ns 82000
  python3 calibrate_gas.py vecop_calib.txt --geth-bench geth_bench.txt
  python3 calibrate_gas.py vecop_calib.txt --ratio 0.040
"""

import re, sys, argparse
from collections import defaultdict

ECRECOVER_GAS = 3000


def parse_bench_lines(filepath):
    results = []
    pat = re.compile(r'^Benchmark(\S+)\s+(\d+)\s+([\d.]+)\s+ns/op')
    with open(filepath) as f:
        for line in f:
            m = pat.match(line.strip())
            if m:
                results.append((m.group(1), float(m.group(3))))
    return results


def parse_vecop_calibration(results):
    data = defaultdict(list)
    pat = re.compile(r'Calib_(\w+?)_(\w+?)_(\w+?)_N(\d+)')
    for name, ns in results:
        m = pat.match(name)
        if m:
            data[(m.group(1), m.group(2), m.group(3))].append((int(m.group(4)), ns))
    return data


def extract_ecrecover_ns(geth_results):
    cands = [ns for name, ns in geth_results if 'ecrecover' in name.lower() or 'Ecrecover' in name]
    if not cands:
        return None
    cands.sort()
    return cands[len(cands) // 2]


def linreg(points):
    n = len(points)
    if n < 2:
        return (points[0][1] if n else 0.0), 0.0, 1.0
    sx  = sum(x for x, _ in points)
    sy  = sum(y for _, y in points)
    sxx = sum(x*x for x, _ in points)
    sxy = sum(x*y for x, y in points)
    d = n*sxx - sx*sx
    if abs(d) < 1e-12:
        return sy/n, 0.0, 0.0
    slope = (n*sxy - sx*sy) / d
    intercept = (sy - slope*sx) / n
    ym = sy/n
    ss_tot = sum((y-ym)**2 for _, y in points)
    ss_res = sum((y-(intercept+slope*x))**2 for x, y in points)
    r2 = 1.0 - ss_res/ss_tot if ss_tot > 0 else 1.0
    return intercept, slope, r2


def main():
    ap = argparse.ArgumentParser(description="Calibrate VECOP gas (ecrecover anchor)")
    ap.add_argument("vecop_bench")
    ap.add_argument("--geth-bench", help="Geth bench output (extracts ecrecover)")
    ap.add_argument("--ecrecover-ns", type=float, default=None,
                    help="Measured ecrecover ns/op (e.g. 82000)")
    ap.add_argument("--ratio", type=float, default=None, help="Override gas/ns")
    ap.add_argument("--margin", type=float, default=1.2, help="Safety margin (default 1.2)")
    ap.add_argument("--impl", default="AVX2", choices=["AVX2","PureGo"])
    args = ap.parse_args()

    vecop_data = parse_vecop_calibration(parse_bench_lines(args.vecop_bench))
    if not vecop_data:
        print("ERROR: No BenchmarkCalib_* lines found.", file=sys.stderr)
        sys.exit(1)

    # ---- gas/ns ratio from ecrecover ----
    gas_per_ns = args.ratio
    ecrecover_ns = args.ecrecover_ns

    if gas_per_ns is None:
        if ecrecover_ns is None and args.geth_bench:
            ecrecover_ns = extract_ecrecover_ns(parse_bench_lines(args.geth_bench))
            if ecrecover_ns is None:
                print("WARNING: ecrecover not found in geth output", file=sys.stderr)

        if ecrecover_ns is None:
            ecrecover_ns = 80000.0
            print("=" * 70)
            print("  Anchor: ecrecover (default estimate ~80us)")
            print("=" * 70)
            print(f"  For accuracy, provide your measurement:")
            print(f"    --ecrecover-ns <ns>")
            print(f"    --geth-bench geth_bench.txt")
        else:
            print("=" * 70)
            print("  Anchor: ecrecover (measured)")
            print("=" * 70)

        gas_per_ns = ECRECOVER_GAS / ecrecover_ns
        print(f"  ecrecover: {ECRECOVER_GAS} gas / {ecrecover_ns:.0f} ns")
        print(f"  ratio:     {gas_per_ns:.6f} gas/ns")
    else:
        ecrecover_ns = ECRECOVER_GAS / gas_per_ns
        print(f"  Override ratio: {gas_per_ns:.6f} gas/ns")

    margin = args.margin
    impl = args.impl

    # ---- Linear regression ----
    print()
    print("=" * 70)
    print(f"  Linear fits ({impl}), margin={margin:.0%}")
    print("=" * 70)

    regressions = {}
    for (i, op, var), pts in sorted(vecop_data.items()):
        if i != impl:
            continue
        pts.sort()
        intercept, slope, r2 = linreg(pts)
        bg = max(1, int(round(intercept * gas_per_ns * margin)))
        plg = max(0.0, slope * gas_per_ns * margin)
        label = f"{op}_{var}"
        regressions[label] = (intercept, slope, r2, bg, plg)
        ns1k = intercept + slope * 1024
        print(f"\n  {op} ({var}): {len(pts)} pts, N={pts[0][0]}..{pts[-1][0]}")
        print(f"    ns = {intercept:.1f} + {slope:.3f}*N  (R^2={r2:.4f})")
        print(f"    base_gas={bg}, per_elem_gas={plg:.4f}")
        print(f"    @N=1024: {ns1k:.0f} ns -> {int(round(ns1k*gas_per_ns*margin))} gas")

    if not regressions:
        print(f"ERROR: no data for impl={impl}", file=sys.stderr)
        sys.exit(1)

    # ---- Worst case = SLOWEST op (highest ns at N=1024) ----
    ref_N = 1024
    ranked = []
    for label, (interc, sl, r2, bg, plg) in regressions.items():
        ns = interc + sl * ref_N
        gas = int(round(ns * gas_per_ns * margin))
        ranked.append((ns, gas, label, interc, sl, bg, plg))
    ranked.sort(reverse=True)

    print()
    print("=" * 70)
    print(f"  Worst-case = SLOWEST op at N={ref_N}")
    print("=" * 70)
    for ns, gas, label, _, _, bg, plg in ranked:
        tag = "  <-- WORST CASE" if label == ranked[0][2] else ""
        print(f"  {label:20s}  {ns:8.0f} ns  {gas:5d} gas{tag}")

    _, _, wlabel, winterc, wslope, wbase, wplg = ranked[0]
    max_base = max(r[5] for r in ranked)
    if max_base > wbase:
        wbase = max_base

    pli = max(1, int(round(wplg))) if wplg >= 0.5 else 1
    plc = f"// {wplg:.4f} gas/N" if wplg >= 0.5 else f"// {wplg:.4f}, rounded up"

    ec_s = f"{ecrecover_ns:.0f}" if ecrecover_ns else "N/A"

    print()
    print("=" * 70)
    print("  Go code")
    print("=" * 70)
    print(f"""
// RequiredGas for VECOP precompile.
// Anchored on ecrecover: {ECRECOVER_GAS} gas / {ec_s} ns = {gas_per_ns:.6f} gas/ns
// Worst-case op: {wlabel} (margin {margin:.0%})
func (v *vecOpPrecompile) RequiredGas(input []byte) uint64 {{
    const (
        headerLen  = 160
        baseGas    = {wbase}
        perElemGas = {pli}  {plc}
    )
    if len(input) <= headerLen {{
        return baseGas
    }}
    totalLanes := uint64(len(input) - headerLen) / 4
    N := totalLanes / 2
    return baseGas + N * perElemGas
}}""")

    print()
    print("  // Per-op breakdown:")
    for ns, gas, label, _, _, bg, plg in ranked:
        print(f"  //   {label:20s}  base={bg:4d}  perElem={max(1,int(round(plg)))}")

    # ---- Gas table ----
    print()
    print("=" * 70)
    print(f"  Gas table ({wlabel})")
    print("=" * 70)
    print(f"  {'N':>6}  {'gas':>7}  {'ns':>9}  {'vs ecrecover':>13}")
    for N in [4, 8, 16, 32, 64, 128, 256, 512, 1024]:
        gas = wbase + pli * N
        ns = winterc + wslope * N
        ratio = ns / ecrecover_ns
        print(f"  {N:>6}  {gas:>7}  {ns:>9.0f}  {ratio:>12.3f}x")

    # ---- Cross-check ----
    print()
    ns1k = winterc + wslope * 1024
    gas1k = wbase + pli * 1024
    print(f"  Cross-check N=1024:")
    print(f"    VECOP:     {gas1k:5d} gas / {ns1k:.0f} ns")
    print(f"    ecrecover: {ECRECOVER_GAS:5d} gas / {ec_s} ns")
    if ecrecover_ns and ecrecover_ns > 0:
        tr = ns1k / ecrecover_ns
        gr = gas1k / ECRECOVER_GAS
        print(f"    time ratio: {tr:.3f}x, gas ratio: {gr:.3f}x")
        if gr < tr * 0.8:
            print(f"    WARNING: possibly UNDERPRICED (gas ratio < 80% of time ratio)")
        else:
            print(f"    OK")


if __name__ == "__main__":
    main()
