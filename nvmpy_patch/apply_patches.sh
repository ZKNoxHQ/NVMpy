#!/usr/bin/env bash
# apply_patches.sh — Apply all coexistence + bench fixes to NVMpy repo.
# Run this once after extracting the patch zip.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

cd "$ROOT"

echo ""
echo "════════════════════════════════════════════════════════════════"
echo "  NVMpy : applying coexistence + ecrecover bench fixes"
echo "════════════════════════════════════════════════════════════════"
echo ""

# ── Fix 1 : remove legacy duplicate gas_table.go ───────────────
if [ -f precompile/gas_table.go ]; then
    echo "[1/4] Removing legacy precompile/gas_table.go (conflict with vecop_gas_table.go)"
    rm precompile/gas_table.go
else
    echo "[1/4] precompile/gas_table.go absent (already cleaned) — OK"
fi

# ── Fix 2 : install patched ckernel.go (uses vecop_avx2.h) ─────
echo "[2/4] Installing precompile/contracts_vecop_ckernel.go (uses vecop_avx2.h)"
cp "$SCRIPT_DIR/precompile/contracts_vecop_ckernel.go" precompile/
head -7 precompile/contracts_vecop_ckernel.go | sed 's/^/      /'

# ── Fix 3 : install ecrecover bench reference ──────────────────
echo "[3/4] Installing precompile/ecrecover_bench_test.go (BenchmarkRefEcrecover)"
cp "$SCRIPT_DIR/precompile/ecrecover_bench_test.go" precompile/

# ── Fix 4 : patch test_precompile.sh ───────────────────────────
echo "[4/4] Patching test_precompile.sh:"
echo "      a) cp precompile_fast.{c,h} → vecop_avx2.{c,h}"
echo "      b) remove the rm-after-cp that was destroying the install"

# (a) Rewrite the cp lines to use vecop_avx2.* destination names
sed -i 's|cp "\$SCRIPT_DIR/precompile/precompile_fast.c" "\$VMDIR/"|cp "$SCRIPT_DIR/precompile/precompile_fast.c" "$VMDIR/vecop_avx2.c"|' test_precompile.sh
sed -i 's|cp "\$SCRIPT_DIR/precompile/precompile_fast.h" "\$VMDIR/"|cp "$SCRIPT_DIR/precompile/precompile_fast.h" "$VMDIR/vecop_avx2.h"|' test_precompile.sh

# (b) Remove the line "rm -f .../vecop_avx2.{c,h}" that comes IMMEDIATELY after
#     the "cp ... contracts_vecop_ckernel.go" line in the AVX2 branch.
#     Keep all other rm lines intact (they belong to the else / pure-Go branch).
awk '
/cp.*contracts_vecop_ckernel.go.*VMDIR/ {
    print
    if (getline next_line > 0) {
        if (next_line ~ /rm -f.*vecop_avx2.c.*vecop_avx2.h/) {
            # skip this line (it would destroy the kernel we just installed)
            next
        } else {
            print next_line
        }
    }
    next
}
{ print }
' test_precompile.sh > test_precompile.sh.tmp && \
mv test_precompile.sh.tmp test_precompile.sh
chmod +x test_precompile.sh

# ── Install the new Makefile ───────────────────────────────────
echo "[bonus] Installing Makefile with 'make all' + _ensure_gas_table"
cp "$SCRIPT_DIR/Makefile" .

echo ""
echo "════════════════════════════════════════════════════════════════"
echo "  ✓ All patches applied"
echo "════════════════════════════════════════════════════════════════"
echo ""
echo "Next steps:"
echo "  cd ~/Desktop/github/work_NVMpy"
echo "  make clean"
echo "  cd ~/go-ethereum && git checkout -- core/vm/ && git clean -fd core/vm/ && cd -"
echo "  pkill -9 geth ; sleep 2"
echo "  make all 2>&1 | tee /tmp/all.log"
echo ""
