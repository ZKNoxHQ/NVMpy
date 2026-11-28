"""Batched, interleaved VECOP NTT for ML-DSA (n = 256, q = 8380417, zeta = 1753) on the exact
VECOP mirror. m polynomials, lane = c * m + p (coefficient c of poly p). Forward = in-place CT
(FIPS 204 zetas), optional flips of coefficient bits 0..2 at the end (output in the order of the
key words: coefficient 8w + f at lane 8w + 7 - f, i.e. c XOR 7) by swapping the STACK inputs;
inverse = GS with n^-1 folded, taking that order (negated, re-indexed twiddles undo the flips).
"""
import sys
sys.path.insert(0, str(__import__("pathlib").Path(__file__).resolve().parents[1] / "bench"))
from _paths import REPO, ED  # noqa: E402  (tools/gasbench on sys.path)
from nvmevm import vecop_run

ADD, SUB, MUL, PERMUTE, REPEAT, RESHAPE, STACK = 0, 1, 2, 4, 6, 7, 8


def vop(op, mod, inbit, lanes):
    fl = b"+-*.PWRHT"[op]
    inp = fl.to_bytes(32, "big") + mod.to_bytes(32, "big") + inbit.to_bytes(32, "big") + b"".join(x.to_bytes(4, "big") for x in lanes)
    out = vecop_run(inp)
    return [int.from_bytes(out[4 * i:4 * i + 4], "big") for i in range(len(out) // 4)]


def brv(i, k): return int(format(i, f"0{k}b")[::-1], 2) if k else 0


def zetas(n, q, z):
    k = n.bit_length() - 1
    return [pow(z, brv(i, k), q) for i in range(n)], [pow(pow(z, -1, q), brv(i, k), q) for i in range(n)]


def fwd_sources(n, q, zt, flipbits):
    """per layer (s = k-1 .. 0): REPEAT source over coefficient blocks of 2^s; entry e of the
    source (K = n / 2^s entries) covers coefficients e*2^s .. : role bit = e & 1 (physical),
    logical block = (e >> 1) XOR (flips already applied above s)"""
    k = n.bit_length() - 1
    out = []
    for s in range(k - 1, -1, -1):
        K = n >> s
        f_above = sum(1 << b for b in flipbits if b > s) >> (s + 1)
        m_l = K // 2               # blocks at this layer
        src = []
        for e in range(K):
            if e & 1:
                blk = (e >> 1) ^ f_above
                src.append(zt[m_l + blk])
            else:
                src.append(1)
        out.append((s, src))
    return out


def inv_sources(n, q, zti, flipbits):
    k = n.bit_length() - 1
    ninv = pow(n, -1, q)
    out = []
    for s in range(k):
        K = n >> s
        flipped = s in flipbits
        f_above = sum(1 << b for b in flipbits if b > s) >> (s + 1)
        m_l = K // 2
        src = []
        for e in range(K):
            if e & 1:
                w = zti[m_l + ((e >> 1) ^ f_above)]
                src.append((q - w) % q if flipped else w)
            else:
                src.append(1)
        if s == k - 1:
            src = [ninv, ninv * zti[1] % q]
        out.append((s, src))
    return out


def fwd(data, n, m, q, zt, flipbits=()):
    """data interleaved (m polys); returns interleaved NTT, flipped bits applied"""
    k = n.bit_length() - 1; lm = m.bit_length() - 1; N = n * m
    for s, src in fwd_sources(n, q, zt, flipbits):
        K = len(src)
        tw = vop(REPEAT, K, k + lm, src + [0] * (2 * N - K))
        prod = vop(MUL, q, k + lm, data + tw)
        sums = vop(ADD, q, s + lm, prod)
        diffs = vop(SUB, q, s + lm, prod)
        a, b = (diffs, sums) if s in flipbits else (sums, diffs)
        if s == k - 1:
            data = a + b
        else:
            data = vop(STACK, 2 | (1 << (s + lm)) << 16, k + lm, a + b + [0] * N)
    return data


def inv(data, n, m, q, zti, flipbits=()):
    k = n.bit_length() - 1; lm = m.bit_length() - 1; N = n * m
    for s, src in inv_sources(n, q, zti, flipbits):
        sums = vop(ADD, q, s + lm, data)
        diffs = vop(SUB, q, s + lm, data)
        merged = sums + diffs if s == k - 1 else vop(STACK, 2 | (1 << (s + lm)) << 16, k + lm, sums + diffs + [0] * N)
        K = len(src)
        tw = vop(REPEAT, K, k + lm, src + [0] * (2 * N - K))
        data = vop(MUL, q, k + lm, merged + tw)
    return data


def interleave(polys):
    m = len(polys); n = len(polys[0])
    return [polys[c % m][c // m] if False else polys[i % m][i // m] for i in range(m * n)]


def deinterleave(v, m):
    n = len(v) // m
    return [[v[c * m + p] for c in range(n)] for p in range(m)]


if __name__ == "__main__":
    import random
    sys.path.insert(0, str(ED / "pythonref"))
    from dilithium_py.dilithium.default_parameters import Dilithium2 as D
    q, n = 8380417, 256
    zt, zti = zetas(n, q, 1753)
    R = D.R if hasattr(D, "R") else None
    rnd = random.Random(3)
    FL = (0, 1, 2)
    for m in (1, 4, 8):
        polys = [[rnd.randrange(q) for _ in range(n)] for _ in range(m)]
        F = deinterleave(fwd(interleave(polys), n, m, q, zt, FL), m)
        # reference: dilithium_py NTT, then the key-word order (c XOR 7)
        ref = []
        for p in polys:
            poly = D.M.ring(p) if hasattr(D, "M") else None
            ref.append(poly)
        from dilithium_py.polynomials.polynomials import PolynomialRingDilithium
        Rg = PolynomialRingDilithium(q, n)
        ok = True
        for p, f in zip(polys, F):
            nt = Rg(p).to_ntt().coeffs
            ok &= all(f[c ^ 7] == nt[c] % q for c in range(n))
        back = deinterleave(inv(interleave(F), n, m, q, zti, FL), m)
        print(f"m = {m}: forward == dilithium_py NTT in key order: {ok}; inverse(forward) == input: {back == polys}")
