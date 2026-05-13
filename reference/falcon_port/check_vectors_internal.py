"""
Internal consistency of the falcon test vectors.

Goal: validate that the 6 arrays extracted from NTT.t.sol are mutually consistent,
without relying on any specific NTT implementation.

If the cycle holds (f_ntt × g_ntt produces f_ntt_mul_g_ntt, AND its inverse NTT
produces f_mul_g), then a correct Python NTT must satisfy:
  - falcon_ntt_fw(f) == f_ntt
  - falcon_ntt_fw(g) == g_ntt
  - falcon_ntt_inv(f_ntt_mul_g_ntt) == f_mul_g

This decouples "are the vectors valid?" from "is my Python correct?".
"""
from falcon_test_vectors import (
    f_12289_512, g_12289_512,
    f_ntt_12289_512, g_ntt_12289_512,
    f_ntt_mul_g_ntt_12289_512, f_mul_g_12289_512,
)

Q = 12289

print("── Internal consistency of falcon test vectors ──\n")

# 1. Pointwise product f_ntt × g_ntt should equal f_ntt_mul_g_ntt
prod = [(a * b) % Q for a, b in zip(f_ntt_12289_512, g_ntt_12289_512)]
ok1 = prod == f_ntt_mul_g_ntt_12289_512
print(f"  [1] f_ntt × g_ntt  ==  f_ntt_mul_g_ntt   →  {'PASS' if ok1 else 'FAIL'}")
if not ok1:
    for i, (p, e) in enumerate(zip(prod, f_ntt_mul_g_ntt_12289_512)):
        if p != e:
            print(f"      first diff at i={i}: got {p}, want {e}")
            break

# 2. f and g must contain only values in [0, Q)
ok2 = all(0 <= x < Q for x in f_12289_512 + g_12289_512)
print(f"  [2] f, g ⊂ [0, {Q})                     →  {'PASS' if ok2 else 'FAIL'}")

# 3. f_ntt, g_ntt, prod, f_mul_g must contain only values in [0, Q)
ok3 = all(0 <= x < Q for x in f_ntt_12289_512 + g_ntt_12289_512
                       + f_ntt_mul_g_ntt_12289_512 + f_mul_g_12289_512)
print(f"  [3] f_ntt, g_ntt, prod, f_mul_g ⊂ [0, {Q}) →  {'PASS' if ok3 else 'FAIL'}")

# 4. f_mul_g should be the negacyclic convolution of f and g
#    (f_mul_g)[k] = sum_{i+j=k} f[i]*g[j] - sum_{i+j=k+n} f[i]*g[j]   (mod q)
N = 512
def negacyclic(a, b, q=Q):
    n = len(a)
    out = [0] * n
    for i in range(n):
        for j in range(n):
            k = i + j
            if k < n:
                out[k] = (out[k] + a[i] * b[j]) % q
            else:
                out[k - n] = (out[k - n] - a[i] * b[j]) % q
    return [x % q for x in out]

# Only compute partial cross-check (full 512² is slow)
partial = negacyclic(f_12289_512[:64] + [0] * (N - 64),
                     g_12289_512[:64] + [0] * (N - 64))
# This has only first 128 entries non-zero
truncated_f = f_12289_512[:64] + [0] * (N - 64)
truncated_g = g_12289_512[:64] + [0] * (N - 64)
# We can't verify f_mul_g this way without doing a full O(N²). Let's do it but slower:
print(f"  [4] (cross-check via O(N²) negacyclic conv — full)")
import time
t0 = time.time()
exact = negacyclic(f_12289_512, g_12289_512)
t1 = time.time()
ok4 = exact == f_mul_g_12289_512
print(f"      computed in {t1-t0:.1f}s          →  {'PASS' if ok4 else 'FAIL'}")
if not ok4:
    for i, (a, b) in enumerate(zip(exact, f_mul_g_12289_512)):
        if a != b:
            print(f"      first diff at i={i}: got {a}, want {b}")
            break

print()
all_ok = ok1 and ok2 and ok3 and ok4
print(f"  ── {'ALL VECTORS MUTUALLY CONSISTENT' if all_ok else 'INCONSISTENCY DETECTED'} ──")
