"""Model of the VECOP Falcon NTT (NVMpy ZKNOX_NTT_NVMpy_Fast algorithm) for any n = 2^k,
run on the exact VECOP mirror (tools/gasbench/nvmevm.vecop_run).

Forward (CT, s = k-1 .. 0): tw = REPEAT_{K=2m}([1, T_0, 1, T_1, .. ]) (T_i = psi_rev[m+i],
m = 2^(k-1-s)), products = data * tw, sums / diffs = ADD / SUB (inBit s), data = STACK(K=2,
block=2^s)(sums | diffs) (identity at s = k-1, skipped).
Inverse (GS, s = 0 .. k-1): sums / diffs = ADD / SUB (inBit s), merged = STACK, data = merged
* REPEAT_{K=2m}([1, Ti_0, ..]) (Ti = psi_inv_rev[m+i], m = 2^(k-1-s)); at s = k-1 the
twiddles [n^-1, n^-1 psi_inv_rev[1]] fold the 1/n scaling.
"""
import sys
sys.path.insert(0, str(__import__("pathlib").Path(__file__).resolve().parents[1] / "bench"))
from _paths import REPO, ED  # noqa: E402  (tools/gasbench on sys.path)
from nvmevm import vecop_run

q = 12289


def brv(i, k):
    return int(format(i, f"0{k}b")[::-1], 2) if k else 0


def tables(n, g):
    k = n.bit_length() - 1
    psi = [pow(g, brv(i, k), q) for i in range(n)]
    gi = pow(g, -1, q)
    psii = [pow(gi, brv(i, k), q) for i in range(n)]
    return psi, psii


def vop(op, mod, inbit, lanes):
    fl = b"+-*.PWRHT"[op]
    inp = fl.to_bytes(32, "big") + mod.to_bytes(32, "big") + inbit.to_bytes(32, "big") + b"".join(x.to_bytes(4, "big") for x in lanes)
    out = vecop_run(inp)
    return [int.from_bytes(out[4 * i:4 * i + 4], "big") for i in range(len(out) // 4)]


ADD, SUB, MUL, REPEAT, STACK = 0, 1, 2, 6, 8


def fwd_sources(psi, n):
    k = n.bit_length() - 1
    out = []
    for layer in range(k):
        m = 1 << layer
        out.append([v for i in range(m) for v in (1, psi[m + i])])
    return out


def inv_sources(psii, n):
    k = n.bit_length() - 1
    out = []
    for s in range(k):
        m = 1 << (k - 1 - s)
        out.append([v for i in range(m) for v in (1, psii[m + i])])
    return out


def nttfw(a, psi):
    n = len(a); k = n.bit_length() - 1
    data = list(a)
    for layer, src in enumerate(fwd_sources(psi, n)):
        s = k - 1 - layer
        K = len(src)
        tw = src if K == n else vop(REPEAT, K, k, src + [0] * (2 * n - K))
        prod = vop(MUL, q, k, data + tw)
        sums = vop(ADD, q, s, prod)
        diffs = vop(SUB, q, s, prod)
        data = sums + diffs if s == k - 1 else vop(STACK, 2 | (1 << s) << 16, k, sums + diffs + [0] * n)
    return data


def nttinv(a, psii):
    n = len(a); k = n.bit_length() - 1
    ninv = pow(n, -1, q)
    data = list(a)
    srcs = inv_sources(psii, n)
    for s in range(k):
        sums = vop(ADD, q, s, data)
        diffs = vop(SUB, q, s, data)
        if s == k - 1:
            merged = sums + diffs
            src = [ninv, ninv * psii[1] % q]
        else:
            merged = vop(STACK, 2 | (1 << s) << 16, k, sums + diffs + [0] * n)
            src = srcs[s]
        K = len(src)
        tw = src if K == n else vop(REPEAT, K, k, src + [0] * (2 * n - K))
        data = vop(MUL, q, k, merged + tw)
    return data


def negacyclic(a, b):
    n = len(a); r = [0] * n
    for i, x in enumerate(a):
        if x:
            for j, y in enumerate(b):
                if i + j < n: r[i + j] += x * y
                else: r[i + j - n] -= x * y
    return [v % q for v in r]


if __name__ == "__main__":
    import random
    rnd = random.Random(1)
    for n, g in ((512, 49), (1024, 7)):
        psi, psii = tables(n, g)
        a = [rnd.randrange(q) for _ in range(n)]
        b = [rnd.randrange(q) for _ in range(n)]
        A = nttfw(a, psi); Bh = nttfw(b, psi)
        assert nttinv(A, psii) == a, "roundtrip"
        prod = nttinv([x * y % q for x, y in zip(A, Bh)], psii)
        assert prod == negacyclic(a, b), "convolution"
        print(f"n = {n}: roundtrip and negacyclic product OK")
    # the 512 sources against the NVMpy constant tables
    import re
    src = open(REPO / "solidity" / "src" / "ethfalcon" / "ZKNOX_NTT_NVMpy_Fast.sol").read()
    fwh = bytes.fromhex(re.search(r'TWIDDLES_FWD = hex"([0-9a-f]+)"', src).group(1))
    psi, psii = tables(512, 49)
    blob = b""
    for l, s in enumerate(fwd_sources(psi, 512)):
        slot = max(8, len(s)); blob += b"".join(x.to_bytes(4, "big") for x in s + [0] * (slot - len(s)))
    print("forward table equals NVMpy TWIDDLES_FWD:", blob == fwh)
