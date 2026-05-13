"""
falcon_port master regression — run this to verify:
  1. falcon test vectors are internally consistent (negacyclic convolution check).
  2. Python falcon NTT reference matches the test vectors.
  3. NVMpy structure + regenerated falcon twiddles reproduces falcon's output bit-exact.

This is the GO/NO-GO gate before touching any Solidity code.
"""
import sys
import os

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.dirname(HERE))  # access to ntt_reference.py

import importlib.util

# Load NVMpy's ops reference
spec = importlib.util.spec_from_file_location(
    "ntt_reference", os.path.join(os.path.dirname(HERE), "ntt_reference.py"))
ntt_ref = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ntt_ref)

Q = 12289
N = 512
N_INV = 12265

from falcon_psi_tables import PSI_REV, PSI_INV_REV
from falcon_test_vectors import (
    f_12289_512, g_12289_512,
    f_ntt_12289_512, g_ntt_12289_512,
    f_ntt_mul_g_ntt_12289_512, f_mul_g_12289_512,
)


# ── Reference Python falcon NTT (direct algorithm, verifies test vectors) ──

def falcon_ntt_fw(a):
    """CT-DIT NTT matching stateless ZKNOX_NTTFW in ZKNOX_NTT.sol."""
    a = list(a)
    t, m = N, 1
    while m < N:
        t >>= 1
        for i in range(m):
            S = PSI_REV[m + i]
            j1 = 2 * i * t
            for j in range(j1, j1 + t):
                U = a[j]
                V = (a[j + t] * S) % Q
                a[j] = (U + V) % Q
                a[j + t] = (U + Q - V) % Q
        m <<= 1
    return a


def falcon_ntt_inv(a):
    """GS-DIF + n^-1 scaling, matching stateless ZKNOX_NTTINV."""
    a = list(a)
    t, m = 1, N
    while m > 1:
        h = m >> 1
        j1 = 0
        for i in range(h):
            S = PSI_INV_REV[h + i]
            for j in range(j1, j1 + t):
                U = a[j]; V = a[j + t]
                a[j] = (U + V) % Q
                a[j + t] = ((U + Q - V) * S) % Q
            j1 += 2 * t
        t <<= 1
        m >>= 1
    return [(x * N_INV) % Q for x in a]


# ── NVMpy-structured NTT (same pipeline as NVMpy solidity, falcon twiddles) ──

def ntt_forward_nvmpy_falcon(a):
    data = list(a)
    for layer in range(9):
        s = 8 - layer
        groups = 1 << layer
        K = 2 * groups
        block = 1 << s

        compact = []
        for g in range(groups):
            compact.extend([1, PSI_REV[groups + g]])
        twiddles = ntt_ref.op_repeat(
            ntt_ref.pad2n(compact + [0] * (N - len(compact))), K, 9)

        products = ntt_ref.op_mul(data + twiddles, Q, 9)
        sums = ntt_ref.op_add(products, Q, s)
        diffs = ntt_ref.op_sub(products, Q, s)
        data = ntt_ref.op_stack(ntt_ref.pad2n(sums + diffs), 2, block, 9)
    return data


def ntt_inverse_nvmpy_falcon(data_in):
    data = list(data_in)
    for s in range(9):
        groups = 1 << (8 - s)
        K = 2 * groups
        block = 1 << s

        sums = ntt_ref.op_add(data, Q, s)
        diffs = ntt_ref.op_sub(data, Q, s)
        merged = ntt_ref.op_stack(ntt_ref.pad2n(sums + diffs), 2, block, 9)

        compact = []
        for g in range(groups):
            compact.extend([1, PSI_INV_REV[groups + g]])
        inv_tw = ntt_ref.op_repeat(
            ntt_ref.pad2n(compact + [0] * (N - len(compact))), K, 9)

        data = ntt_ref.op_mul(merged + inv_tw, Q, 9)
    return [(d * N_INV) % Q for d in data]


# ── Regressions ──

def run_all():
    print("════════════════════════════════════════════════════════")
    print("  falcon_port master regression")
    print("════════════════════════════════════════════════════════")

    # Stage 1: internal consistency of the falcon test vectors (no NTT used)
    print("\n── Stage 1: vector internal consistency ──")
    prod = [(a * b) % Q for a, b in zip(f_ntt_12289_512, g_ntt_12289_512)]
    s1 = (prod == f_ntt_mul_g_ntt_12289_512)
    print(f"  [1.1] f_ntt × g_ntt == f_ntt_mul_g_ntt        →  {'PASS' if s1 else 'FAIL'}")

    def negacyclic(a, b):
        out = [0] * N
        for i in range(N):
            for j in range(N):
                k = i + j
                if k < N:
                    out[k] = (out[k] + a[i] * b[j]) % Q
                else:
                    out[k - N] = (out[k - N] - a[i] * b[j]) % Q
        return [x % Q for x in out]
    s2 = (negacyclic(f_12289_512, g_12289_512) == f_mul_g_12289_512)
    print(f"  [1.2] negacyclic(f, g) == f_mul_g (O(N²))     →  {'PASS' if s2 else 'FAIL'}")

    # Stage 2: Python falcon reference matches test vectors
    print("\n── Stage 2: Python falcon NTT reference ──")
    s3 = (falcon_ntt_fw(f_12289_512) == f_ntt_12289_512)
    print(f"  [2.1] falcon_ntt_fw(f) == f_ntt              →  {'PASS' if s3 else 'FAIL'}")
    s4 = (falcon_ntt_fw(g_12289_512) == g_ntt_12289_512)
    print(f"  [2.2] falcon_ntt_fw(g) == g_ntt              →  {'PASS' if s4 else 'FAIL'}")
    s5 = (falcon_ntt_inv(f_ntt_mul_g_ntt_12289_512) == f_mul_g_12289_512)
    print(f"  [2.3] falcon_ntt_inv(prod) == f_mul_g        →  {'PASS' if s5 else 'FAIL'}")

    # Stage 3: NVMpy structure + falcon twiddles matches falcon exactly
    print("\n── Stage 3: NVMpy structure + regenerated falcon twiddles ──")
    s6 = (ntt_forward_nvmpy_falcon(f_12289_512) == f_ntt_12289_512)
    print(f"  [3.1] nvmpy_falcon fwd(f) == f_ntt           →  {'PASS' if s6 else 'FAIL'}")
    s7 = (ntt_forward_nvmpy_falcon(g_12289_512) == g_ntt_12289_512)
    print(f"  [3.2] nvmpy_falcon fwd(g) == g_ntt           →  {'PASS' if s7 else 'FAIL'}")
    s8 = (ntt_inverse_nvmpy_falcon(f_ntt_mul_g_ntt_12289_512) == f_mul_g_12289_512)
    print(f"  [3.3] nvmpy_falcon inv(prod) == f_mul_g      →  {'PASS' if s8 else 'FAIL'}")
    s9 = (ntt_inverse_nvmpy_falcon(ntt_forward_nvmpy_falcon(f_12289_512)) == f_12289_512)
    print(f"  [3.4] nvmpy_falcon inv(fwd(f)) == f          →  {'PASS' if s9 else 'FAIL'}")

    fw_f = ntt_forward_nvmpy_falcon(f_12289_512)
    fw_g = ntt_forward_nvmpy_falcon(g_12289_512)
    prod = [(a * b) % Q for a, b in zip(fw_f, fw_g)]
    fmg = ntt_inverse_nvmpy_falcon(prod)
    s10 = (fmg == f_mul_g_12289_512)
    print(f"  [3.5] nvmpy_falcon HALFMUL(f,g) == f*g       →  {'PASS' if s10 else 'FAIL'}")

    all_ok = all([s1, s2, s3, s4, s5, s6, s7, s8, s9, s10])
    print("\n" + "═" * 56)
    if all_ok:
        print("  ✓ ALL PASS — safe to port to Solidity")
    else:
        print("  ✗ FAIL — do NOT touch Solidity yet")
    print("═" * 56)
    return all_ok


if __name__ == "__main__":
    ok = run_all()
    sys.exit(0 if ok else 1)
