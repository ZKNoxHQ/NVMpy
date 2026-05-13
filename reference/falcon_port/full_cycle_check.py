"""
Verify the full falcon NTT cycle using the actual psi_rev / psi_inv_rev tables.
This is now our canonical Python reference for the falcon NTT.
"""
from falcon_test_vectors import (
    f_12289_512, g_12289_512,
    f_ntt_12289_512, g_ntt_12289_512,
    f_ntt_mul_g_ntt_12289_512, f_mul_g_12289_512,
)
from falcon_psi_tables import PSI_REV, PSI_INV_REV

Q = 12289
N = 512
N_INV = 12265   # n^-1 mod Q

def falcon_ntt_fw(a):
    """CT-DIT, matches stateless ZKNOX_NTTFW in ZKNOX_NTT.sol."""
    a = list(a)
    t = N; m = 1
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
    """GS-DIF + final n^-1 scaling, matches stateless ZKNOX_NTTINV."""
    a = list(a)
    t = 1; m = N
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

print("── Full falcon NTT cycle check ──\n")

# 1. NTTFW(f) == f_ntt
ok1 = falcon_ntt_fw(f_12289_512) == f_ntt_12289_512
print(f"  [1] NTTFW(f) == f_ntt                    →  {'PASS' if ok1 else 'FAIL'}")

# 2. NTTFW(g) == g_ntt
ok2 = falcon_ntt_fw(g_12289_512) == g_ntt_12289_512
print(f"  [2] NTTFW(g) == g_ntt                    →  {'PASS' if ok2 else 'FAIL'}")

# 3. f_ntt × g_ntt == f_ntt_mul_g_ntt
prod = [(a * b) % Q for a, b in zip(f_ntt_12289_512, g_ntt_12289_512)]
ok3 = prod == f_ntt_mul_g_ntt_12289_512
print(f"  [3] f_ntt × g_ntt == f_ntt_mul_g_ntt     →  {'PASS' if ok3 else 'FAIL'}")

# 4. NTTINV(f_ntt_mul_g_ntt) == f_mul_g
ok4 = falcon_ntt_inv(f_ntt_mul_g_ntt_12289_512) == f_mul_g_12289_512
print(f"  [4] NTTINV(prod) == f_mul_g              →  {'PASS' if ok4 else 'FAIL'}")

# 5. NTTINV(NTTFW(f)) == f
ok5 = falcon_ntt_inv(falcon_ntt_fw(f_12289_512)) == f_12289_512
print(f"  [5] NTTINV(NTTFW(f)) == f                →  {'PASS' if ok5 else 'FAIL'}")

# 6. NTTINV(NTTFW(f) × NTTFW(g)) == f *_neg g (the HALFMUL chain)
fw_f = falcon_ntt_fw(f_12289_512)
fw_g = falcon_ntt_fw(g_12289_512)
prod = [(a * b) % Q for a, b in zip(fw_f, fw_g)]
fmg = falcon_ntt_inv(prod)
ok6 = fmg == f_mul_g_12289_512
print(f"  [6] NTTINV(NTTFW(f) × NTTFW(g)) == f*g   →  {'PASS' if ok6 else 'FAIL'}")

print()
all_ok = all([ok1, ok2, ok3, ok4, ok5, ok6])
print(f"  ── {'falcon Python reference is CORRECT' if all_ok else 'FAIL'} ──")
