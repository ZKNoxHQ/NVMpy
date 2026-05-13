#!/usr/bin/env python3
"""
ntt_reference.py — NVMpy Falcon-512 NTT reference implementation.

Mirrors the precompile ops: REPEAT, MUL, ADD, SUB, STACK.
Used for cross-checking Solidity and Go implementations.

Usage:
    python3 ntt_reference.py                    # run all tests
    python3 ntt_reference.py --forward-hash     # print keccak256 of NTT(testPoly)
    python3 ntt_reference.py --inverse-hash     # print keccak256 of iNTT(NTT(testPoly))
    python3 ntt_reference.py --roundtrip-hash   # print keccak256 of iNTT(NTT(testPoly))
"""
import struct
import hashlib
import sys

Q = 12289
N = 512
PSI = 10302
INV_PSI = 8974
N_INV = 12265


def modpow(b, e, m):
    return pow(b, e, m)


def bit_rev(x, bits):
    r = 0
    for _ in range(bits):
        r = (r << 1) | (x & 1)
        x >>= 1
    return r


# Precomputed twiddle tables
PSI_REV = [modpow(PSI, bit_rev(i, 9), Q) for i in range(N)]
INV_PSI_REV = [modpow(INV_PSI, bit_rev(i, 9), Q) for i in range(N)]


def gather(data, inBit):
    """Split data[2N] into A[N], B[N] by inBit."""
    A, B = [], []
    for i in range(len(data)):
        if (i >> inBit) & 1 == 0:
            A.append(data[i])
        else:
            B.append(data[i])
    n = len(data) // 2
    return A[:n], B[:n]


def op_add(data, mod, inBit):
    A, B = gather(data, inBit)
    return [(A[j] + B[j]) % mod for j in range(len(A))]


def op_sub(data, mod, inBit):
    A, B = gather(data, inBit)
    return [(A[j] + mod - B[j]) % mod for j in range(len(A))]


def op_mul(data, mod, inBit):
    A, B = gather(data, inBit)
    return [(A[j] * B[j]) % mod for j in range(len(A))]


def op_repeat(data, K, inBit):
    A, _ = gather(data, inBit)
    n = len(A)
    return [A[(j * K) // n] for j in range(n)]


def op_stack(data, K, block, inBit):
    A, _ = gather(data, inBit)
    n = len(A)
    part_sz = n // K
    C = [0] * n
    for j in range(n):
        b = j % block
        k_idx = (j // block) % K
        g_idx = j // (K * block)
        C[j] = A[k_idx * part_sz + g_idx * block + b]
    return C


def pad2n(arr):
    """Pad array to 2N with zeros (B side unused)."""
    return arr + [0] * len(arr)


def ntt_forward(a):
    """Forward NTT: a[512] -> NTT(a)[512]."""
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

        # 2. MUL: products = data * twiddles
        products = op_mul(data + twiddles, Q, 9)

        # 3. ADD: sums
        sums = op_add(products, Q, s)

        # 4. SUB: diffs
        diffs = op_sub(products, Q, s)

        # 5. STACK: merge
        data = op_stack(pad2n(sums + diffs), 2, block, 9)

    return data


def ntt_inverse(data_in):
    """Inverse NTT: NTT(a)[512] -> a[512]."""
    data = list(data_in)
    for s in range(9):
        groups = 1 << (8 - s)
        K = 2 * groups
        block = 1 << s

        # 1. ADD
        sums = op_add(data, Q, s)

        # 2. SUB
        diffs = op_sub(data, Q, s)

        # 3. STACK: merge
        merged = op_stack(pad2n(sums + diffs), 2, block, 9)

        # 4. REPEAT: inv twiddles
        compact = []
        for g in range(groups):
            compact.extend([1, INV_PSI_REV[groups + g]])
        inv_tw = op_repeat(pad2n(compact + [0] * (N - len(compact))), K, 9)

        # 5. MUL
        data = op_mul(merged + inv_tw, Q, 9)

    # Scale by N^-1
    data = [(d * N_INV) % Q for d in data]
    return data


def test_poly():
    """Standard test polynomial: a[i] = (i*37+5) % Q."""
    return [(i * 37 + 5) % Q for i in range(N)]


def pack_be(arr):
    """Pack uint32 array to big-endian bytes (8 per word)."""
    buf = bytearray()
    for v in arr:
        buf += struct.pack(">I", v)
    return bytes(buf)


def keccak256(data):
    """Keccak-256 hash (same as Solidity keccak256)."""
    from Crypto.Hash import keccak
    k = keccak.new(digest_bits=256)
    k.update(data)
    return k.hexdigest()


def keccak256_fallback(data):
    """Fallback using pysha3 or hashlib."""
    try:
        import sha3
        k = sha3.keccak_256()
        k.update(data)
        return k.hexdigest()
    except ImportError:
        pass
    try:
        k = hashlib.new("keccak_256")
        k.update(data)
        return k.hexdigest()
    except ValueError:
        # Last resort: use pysha3
        raise ImportError("Install pycryptodome or pysha3: pip install pycryptodome")


def hash_ntt(arr):
    """Compute keccak256 of packed NTT output."""
    packed = pack_be(arr)
    try:
        return keccak256(packed)
    except ImportError:
        return keccak256_fallback(packed)


# ════════════════════════════════════════════════════
# Tests
# ════════════════════════════════════════════════════
def test_roundtrip():
    import random
    print("  Roundtrip (10 seeds)... ", end="", flush=True)
    for seed in range(10):
        rng = random.Random(seed)
        poly = [rng.randint(0, Q - 1) for _ in range(N)]
        rec = ntt_inverse(ntt_forward(poly))
        assert rec == poly, f"FAIL seed={seed}"
    print("PASS")


def test_zero():
    print("  Zero... ", end="", flush=True)
    z = ntt_forward([0] * N)
    assert all(v == 0 for v in z), "FAIL"
    print("PASS")


def test_linearity():
    import random
    print("  Linearity (5 seeds)... ", end="", flush=True)
    for seed in range(5):
        rng = random.Random(seed)
        a = [rng.randint(0, Q - 1) for _ in range(N)]
        b = [rng.randint(0, Q - 1) for _ in range(N)]
        ntt_ab = ntt_forward([(a[i] + b[i]) % Q for i in range(N)])
        ntt_a = ntt_forward(a)
        ntt_b = ntt_forward(b)
        ntt_sum = [(ntt_a[i] + ntt_b[i]) % Q for i in range(N)]
        assert ntt_ab == ntt_sum, f"FAIL seed={seed}"
    print("PASS")


def test_range():
    import random
    print("  Range... ", end="", flush=True)
    for seed in range(10):
        rng = random.Random(seed)
        poly = [rng.randint(0, Q - 1) for _ in range(N)]
        r = ntt_forward(poly)
        assert all(0 <= v < Q for v in r), f"FAIL seed={seed}"
    print("PASS")


def test_scaling():
    import random
    print("  Scaling... ", end="", flush=True)
    rng = random.Random(42)
    a = [rng.randint(0, Q - 1) for _ in range(N)]
    c = 42
    ntt_ca = ntt_forward([(c * x) % Q for x in a])
    c_ntt_a = [(c * x) % Q for x in ntt_forward(a)]
    assert ntt_ca == c_ntt_a, "FAIL"
    print("PASS")


def test_identity():
    import random
    print("  Identity (a * [1,0,...] == a)... ", end="", flush=True)
    rng = random.Random(42)
    a = [rng.randint(0, Q - 1) for _ in range(N)]
    one = [1] + [0] * (N - 1)
    Na = ntt_forward(a)
    Nb = ntt_forward(one)
    Nc = [(Na[i] * Nb[i]) % Q for i in range(N)]
    result = ntt_inverse(Nc)
    assert result == a, "FAIL"
    print("PASS")


def test_deterministic():
    print("  Deterministic... ", end="", flush=True)
    a = test_poly()
    r1 = ntt_forward(a)
    r2 = ntt_forward(a)
    assert r1 == r2, "FAIL"
    print("PASS")


def run_tests():
    print("═══ NVMpy NTT Python Reference Tests ═══")
    test_roundtrip()
    test_zero()
    test_linearity()
    test_range()
    test_scaling()
    test_identity()
    test_deterministic()
    print("═══ All tests PASS ═══")


if __name__ == "__main__":
    if "--forward-hash" in sys.argv:
        h = hash_ntt(ntt_forward(test_poly()))
        print(f"0x{h}")
    elif "--inverse-hash" in sys.argv or "--roundtrip-hash" in sys.argv:
        h = hash_ntt(ntt_inverse(ntt_forward(test_poly())))
        print(f"0x{h}")
    else:
        run_tests()
        # Also print hashes for cross-checking
        try:
            fwd = ntt_forward(test_poly())
            print(f"\nForward hash:  0x{hash_ntt(fwd)}")
            rec = ntt_inverse(fwd)
            print(f"Roundtrip hash: 0x{hash_ntt(rec)}")
            poly = test_poly()
            print(f"Input hash:     0x{hash_ntt(poly)}")
            assert hash_ntt(rec) == hash_ntt(poly), "Roundtrip hash mismatch!"
            print("Cross-check: roundtrip hash == input hash ✓")
        except ImportError as e:
            print(f"\n(Skipping hash output: {e})")
