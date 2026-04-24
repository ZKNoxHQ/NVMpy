#!/usr/bin/env python3
"""
ntt_optimized_check.py — Verification that OPT 1+2+3 preserve semantics.

Simulates the OPTIMIZED Solidity NTT pipeline (persistent data, skipped STACK
at s=8 boundary layer, fused n^-1 into s=8 inverse twiddles) and cross-checks
against the canonical reference in ntt_reference.py on 20 random polynomials.
"""
import random
from ntt_reference import (
    Q, N, N_INV, PSI_REV, INV_PSI_REV,
    op_add, op_sub, op_mul, op_repeat, op_stack, pad2n,
    ntt_forward as ref_ntt_forward,
    ntt_inverse as ref_ntt_inverse,
)


def ntt_forward_opt(a):
    """Forward NTT matching the optimized Solidity pipeline (OPT 1 + OPT 3).

    - Data is treated as a single persistent buffer (no per-layer mcopy).
    - At s=8, STACK(K=2, block=256) is the identity; instead of calling it,
      ADD output is placed into data[0..N/2] and SUB output into data[N/2..N].
    """
    data = list(a)
    for layer in range(9):
        s = 8 - layer
        groups = 1 << layer
        K = 2 * groups
        block = 1 << s

        # 1. REPEAT: build twiddles
        compact = []
        for g in range(groups):
            compact.extend([1, PSI_REV[groups + g]])
        twiddles = op_repeat(pad2n(compact + [0] * (N - len(compact))), K, 9)

        # 2. MUL: products
        products = op_mul(data + twiddles, Q, 9)

        # 3. ADD / SUB
        sums = op_add(products, Q, s)
        diffs = op_sub(products, Q, s)

        # 4. Merge — OPT 3: at s=8, skip STACK and write halves directly.
        if s == 8:
            data = sums + diffs          # identity equivalent of STACK(K=2, block=256)
        else:
            data = op_stack(pad2n(sums + diffs), 2, block, 9)

    return data


# The compact inv_twiddles at s=8 in the reference are [1, INV_PSI_REV[1]].
# After OPT 2 fusion: [N_INV, (N_INV * INV_PSI_REV[1]) mod Q].
FUSED_S8_INV_TW = [N_INV % Q, (N_INV * INV_PSI_REV[1]) % Q]


def ntt_inverse_opt(data_in):
    """Inverse NTT matching the optimized Solidity pipeline (OPT 1 + OPT 2 + OPT 3).

    - OPT 2: at s=8, the compact inv twiddles [1, ω^{-1}] become
             [N_INV, (N_INV * ω^{-1}) mod Q], which fuses the final n^-1 scaling.
             The post-loop scaling is therefore removed.
    - OPT 3: at s=8, STACK is identity, so [sums|diffs] feeds MUL directly.
    """
    data = list(data_in)
    for s in range(9):
        groups = 1 << (8 - s)
        K = 2 * groups
        block = 1 << s

        sums = op_add(data, Q, s)
        diffs = op_sub(data, Q, s)

        if s == 8:
            merged = sums + diffs  # OPT 3
            # OPT 2: fused compact twiddles.
            compact = FUSED_S8_INV_TW
        else:
            merged = op_stack(pad2n(sums + diffs), 2, block, 9)
            compact = []
            for g in range(groups):
                compact.extend([1, INV_PSI_REV[groups + g]])

        inv_tw = op_repeat(pad2n(compact + [0] * (N - len(compact))), K, 9)
        data = op_mul(merged + inv_tw, Q, 9)
    # No post-loop scaling: fused into s=8 twiddles.
    return data


def main():
    print("═══ NVMpy Optimized NTT — Cross-check vs reference ═══")
    print(f"  FUSED s=8 compact twiddles: {FUSED_S8_INV_TW}")
    print(f"    Expected: [12265, 10918] (since 12265 * 10810 mod 12289 = 10918)")
    assert FUSED_S8_INV_TW == [12265, 10918], "Fused constant mismatch!"
    print("  ✓ Fused constants verified")
    print()

    # 1. Forward match
    print("  Forward NTT match (20 seeds)... ", end="", flush=True)
    for seed in range(20):
        rng = random.Random(seed)
        poly = [rng.randint(0, Q - 1) for _ in range(N)]
        ref = ref_ntt_forward(poly)
        opt = ntt_forward_opt(poly)
        assert ref == opt, f"FAIL fwd seed={seed}"
    print("PASS")

    # 2. Inverse match
    print("  Inverse NTT match (20 seeds)... ", end="", flush=True)
    for seed in range(20):
        rng = random.Random(seed)
        poly = [rng.randint(0, Q - 1) for _ in range(N)]
        freq = ref_ntt_forward(poly)
        ref = ref_ntt_inverse(freq)
        opt = ntt_inverse_opt(freq)
        assert ref == opt, f"FAIL inv seed={seed}"
    print("PASS")

    # 3. Roundtrip through optimized both ways
    print("  Optimized fwd+inv roundtrip (20 seeds)... ", end="", flush=True)
    for seed in range(20):
        rng = random.Random(seed)
        poly = [rng.randint(0, Q - 1) for _ in range(N)]
        rec = ntt_inverse_opt(ntt_forward_opt(poly))
        assert rec == poly, f"FAIL roundtrip seed={seed}"
    print("PASS")

    # 4. Edge cases
    print("  Edge cases (zero, all-one, max)... ", end="", flush=True)
    for poly in ([0] * N, [1] * N, [Q - 1] * N):
        assert ntt_forward_opt(poly) == ref_ntt_forward(poly), "edge fwd"
        assert ntt_inverse_opt(ref_ntt_forward(poly)) == poly, "edge roundtrip"
    print("PASS")

    print()
    print("═══ All cross-checks PASS ═══")
    print("  → OPT 1 (persistent data layout)   — semantics preserved")
    print("  → OPT 2 (fused n^-1 into s=8)      — semantics preserved")
    print("  → OPT 3 (skip identity STACK at s=8) — semantics preserved")


if __name__ == "__main__":
    main()
