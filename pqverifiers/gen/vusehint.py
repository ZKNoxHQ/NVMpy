#!/usr/bin/env python3
"""UseHint + w1Encode of ML-DSA (FIPS 204 Alg. 40 and 28) on VECOP: model, tables, check.

For r in [0, q) (output of the inverse NTT) and the hint bit h of each coefficient:
  u = ceil(r / g2) = floor((r + g2 - 1) / g2) in [0, 2m], so that a1 = u >> 1 and
  [r0 > 0] = u & 1 (Decompose: r + g2 - 1 = a1 * 2g2 + rho, rho = r0 + g2 - 1; the wrap
  case a1 = m has rho < g2, hence r0 <= 0, as FIPS 204 requires).
  e   = (0 - r) mod g2                    SUB  mod g2          (zero vector Z, r)
  s   = r + e = g2 * u                    ADD  mod 2^32
  idx = (s + K) mod M = c * u + j         ADD  mod M, with g2 = c (mod M) and K = j = 2f + h
                                          < c, f = coefficient mod P (position in its group)
  out = LUT[idx]                          PERMUTE: UseHint value, already placed at its bits
  sum of the P lanes of each group        ADD with inBit 0, log2 P times
K comes from one WHERE per polynomial (mask = hint mask, bit-reversed for WHERE's MSB-first
order) on a tiled pattern [2f | 2f + 1] read with inBit = log2 P.
  ML-DSA-65/87: P = 8, a lane of the result = 8 coefficients of 4 bits = 4 bytes of w1, in
                order; c = 16, M = 1259.
  ML-DSA-44:    P = 4, a lane = 4 coefficients of 6 bits = 3 bytes of w1 as [00 b0 b1 b2];
                c = 10, M = 1013; the lanes are compacted to 3 bytes in EVM.
Run: vusehint.py  (checks the model on the VECOP mirror against FIPS 204 UseHint / w1Encode)
"""
import sys, random
sys.path.insert(0, str(__import__("pathlib").Path(__file__).resolve().parents[1] / "bench"))
import _paths  # noqa: F401,E402  (tools/gasbench on sys.path)
from nvmevm import vecop_run  # noqa: E402

Q = 8380417
LV = {  # level: (g2, k, kp, P, c, M)
    44: ((Q - 1) // 88, 4, 4, 4, 10, 1013),
    65: ((Q - 1) // 32, 6, 8, 8, 16, 1259),
    87: ((Q - 1) // 32, 8, 8, 8, 16, 1259),
}


def params(lvl):
    g2, k, kp, P, c, M = LV[lvl]
    m = (Q - 1) // (2 * g2)
    U = 2 * m + 1
    assert g2 % M == c and c >= 2 * P and c * (U - 1) + 2 * P <= M <= 256 * kp
    return dict(g2=g2, k=k, kp=kp, P=P, c=c, M=M, m=m, U=U, N=256 * kp, lgP=P.bit_length() - 1)


def place(lvl, f, v):
    """bits of the BE lane of group position f holding the w1 value v"""
    if lvl == 44:   # 4 x 6 bits -> bytes b0 b1 b2 at bits 16, 8, 0 of the lane
        return [v << 16, ((v & 3) << 22) | ((v >> 2) << 8), ((v & 15) << 12) | (v >> 4), v << 2][f]
    return v << [24, 28, 16, 20, 8, 12, 0, 4][f]


def lut(lvl):
    p = params(lvl); m = p["m"]
    t = [0] * (p["c"] * (p["U"] - 1) + 2 * p["P"])
    for u in range(p["U"]):
        a1, pos = u >> 1, u & 1
        for h in (0, 1):
            v = (a1 + (1 if pos else -1)) % m if h else a1 % m
            for f in range(p["P"]):
                t[p["c"] * u + 2 * f + h] = place(lvl, f, v)
    return t


def ktile(lvl):
    """512 lanes read by WHERE with inBit = log2 P: A = 2f, B = 2f + 1"""
    P = params(lvl)["P"]
    return [2 * (w % P) + ((w // P) & 1) for w in range(512)]


def rev256(x):
    return int(format(x, "0256b")[::-1], 2)


def lanes(v):
    return b"".join(x.to_bytes(4, "big") for x in v)


def op(flag, param, inbit, data):
    p = param if isinstance(param, bytes) else param.to_bytes(32, "big")
    out = vecop_run(flag.to_bytes(32, "big") + p + inbit.to_bytes(32, "big") + data)
    return [int.from_bytes(out[4 * i:4 * i + 4], "big") for i in range(len(out) // 4)]


def model(lvl, r, masks):
    """r: kp*256 coefficients (polynomial i at 256 i), masks: k ints (bit t = hint of coeff t)"""
    p = params(lvl); N, P = p["N"], p["P"]
    e = op(0x2d, p["g2"], (N).bit_length() - 1, lanes([0] * N + r))
    s = op(0x2b, 0, (N).bit_length() - 1, lanes(r + e))
    K = []
    for i in range(p["kp"]):
        K += op(0x57, rev256(masks[i]).to_bytes(32, "big"), p["lgP"], lanes(ktile(lvl))) if i < p["k"] else [0] * 256
    idx = op(0x2b, p["M"], (N).bit_length() - 1, lanes(s + K))
    L = lut(lvl); L = L + [0] * (N - len(L))
    out = op(0x50, 0, (N).bit_length() - 1, lanes(idx + L))
    n = N
    while n > N // P:
        out = op(0x2b, 0, 0, lanes(out)[:4 * n]); n //= 2
        out = out[:n]
    b = lanes(out)
    if lvl == 44:
        return b"".join(b[4 * i + 1:4 * i + 4] for i in range(p["k"] * 64))
    return b[:p["k"] * 128]


def ref(lvl, r, masks):
    p = params(lvl); g2, m = p["g2"], p["m"]
    bits = 6 if lvl == 44 else 4
    out = b""
    for i in range(p["k"]):
        acc = 0
        for t in range(256):
            rp = r[256 * i + t] % Q
            r0 = rp % (2 * g2)
            if r0 > g2:
                r0 -= 2 * g2
            if rp - r0 == Q - 1:
                r1, r0 = 0, r0 - 1
            else:
                r1 = (rp - r0) // (2 * g2)
            h = (masks[i] >> t) & 1
            v = ((r1 + 1) % m if r0 > 0 else (r1 - 1) % m) if h else r1
            acc |= v << (bits * t)
        out += acc.to_bytes(bits * 32, "little")
    return out


def check(trials=40):
    rnd = random.Random(7)
    for lvl in (44, 65, 87):
        p = params(lvl); g2 = p["g2"]
        edges = sorted({x % Q for a in range(0, 2 * p["m"] + 2) for x in (a * g2 - 1, a * g2, a * g2 + 1)} | {0, 1, Q - 2, Q - 1})
        for t in range(trials):
            r = [rnd.randrange(Q) for _ in range(p["N"])]
            if t < 4:
                for i in range(len(edges)):
                    r[(37 * i + t) % (256 * p["k"])] = edges[i]
            masks = [rnd.getrandbits(256) if t % 2 else rnd.getrandbits(256) & rnd.getrandbits(256) & rnd.getrandbits(256)
                     for _ in range(p["k"])]
            assert model(lvl, r, masks) == ref(lvl, r, masks), (lvl, t)
        print(f"ML-DSA-{lvl}: UseHint + w1Encode on the VECOP mirror = FIPS 204 ({trials} cases), "
              f"LUT {len(lut(lvl))} lanes, M = {p['M']}, c = {p['c']}")


if __name__ == "__main__":
    check()
