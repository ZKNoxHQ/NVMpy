#!/usr/bin/env python3
"""Emits ZKNOX_NTT_dilithium_vecop.sol: the ML-DSA (FIPS 204) second verification stage through
VECOP for ML-DSA-44 / 65 / 87, in place of ETHDILITHIUM's dilithiumCore2Calldata{,65,87}: same
inputs (calldata key, packed z, packed c, hint masks), same output (w1Encode of UseHint).

  ẑ, ĉ   PERMUTE (packed 4x64 lanes -> natural u32), RESHAPE to interleaved (lane = c*m + p),
         batched CT NTT (FIPS zetas) whose last three layers swap their STACK inputs so that the
         output is in the order of the key words (coefficient 8w + f at lane 8w + 7 - f),
         RESHAPE back to one poly per 256 lanes
  matvec per row: CALLDATACOPY of A_i, MUL [A_i | ẑ], ADD tree over j; then MUL [t1 | ĉ...]
         and SUB for the k rows at once
  ŵ      RESHAPE to interleaved, batched GS INTT taking the key order (negated, re-indexed
         twiddles on its first three layers), 1/n folded, RESHAPE back to one poly per KB
  w1     UseHint and w1Encode (vusehint.py): SUB mod g2, ADD, ADD mod M, WHERE per polynomial
         for the hints, PERMUTE into a lookup table, group sums (44: 3-byte compaction in EVM)
Model and checks: vnttb.py (batched NTT against dilithium_py), vusehint.py (UseHint / w1Encode
against FIPS 204), forge tests (KAT, and w1 bit-exact against dilithiumCore2Calldata with
arbitrary hint masks).
"""
import sys
from vnttb import zetas, fwd_sources, inv_sources
import vusehint

Q = 8380417; N0 = 256; ZETA = 1753; FL = (0, 1, 2)


def tables():
    zt, zti = zetas(N0, Q, ZETA)
    fw = fwd_sources(N0, Q, zt, FL)          # [(s, src)] s = 7 .. 0
    iv = inv_sources(N0, Q, zti, FL)         # s = 0 .. 7
    blob = b""; fm = []; im = []
    for s, src in fw:
        fm.append((len(blob), 4 * len(src), len(src))); blob += b"".join(x.to_bytes(4, "big") for x in src)
    for s, src in iv:
        im.append((len(blob), 4 * len(src), len(src))); blob += b"".join(x.to_bytes(4, "big") for x in src)
    # PERMUTE: packed (64 words of four 64-bit lanes, coefficient 4w + f in bits 64f) -> natural
    BIG = 0xffffffff
    idxz = [8 * (c >> 2) + 7 - 2 * (c & 3) for c in range(256)] + [BIG] * 256
    off_z = len(blob); blob += b"".join(x.to_bytes(4, "big") for x in idxz)
    return blob, fm, im, off_z


def p16(v):
    assert all(0 <= x < 65536 for x in v)
    return "0x" + format(sum(x << (16 * i) for i, x in enumerate(v)), "x")


def lay(m):
    """compact NTT scratch: D data (header at 0), T twiddles / sums, P products / merged,
    S sums+diffs (forward) or twiddles (inverse); the forward STACK reads S..S+2V"""
    V = 1024 * m
    D = 96; T = D + V; P = T + V; S = P + V
    return dict(V=V, D=D, T=T, P=P, S=S, Dd=S + V // 2, size=S + 2 * V + 32)


def ntt_fwd(m, fm):
    lm = m.bit_length() - 1; L = lay(m); V = L["V"]; N = N0 * m; lg = 8 + lm
    D, T, P, S, Dd = L["D"], L["T"], L["P"], L["S"], L["Dd"]
    off, nb, kk = p16([o for o, _, _ in fm]), p16([b for _, b, _ in fm]), p16([c for _, _, c in fm])
    return f"""/// @dev forward NTT of m = {m} interleaved polynomials (lane = c * {m} + p) at B+{D}, in place;
///      FIPS 204 zetas, output in the key-word order (coefficient bits 0..2 flipped). The
///      REPEAT of the twiddles stages its source in the products / sums slots, dead then.
function _vdNttFwd{m}(uint256 B, uint256 tw) view {{
    assembly ("memory-safe") {{
        for {{ let layer := 0 }} lt(layer, 8) {{ layer := add(layer, 1) }} {{
            let s := sub(7, layer)
            {{
                let o := and(shr(shl(4, layer), {off}), 0xffff)
                let nb := and(shr(shl(4, layer), {nb}), 0xffff)
                let rK := and(shr(shl(4, layer), {kk}), 0xffff)
                switch eq(rK, {N})
                case 1 {{ mcopy(add(B, {T}), add(tw, o), nb) }}
                default {{
                    mstore(add(B, {P - 96}), 0x52)
                    mstore(add(B, {P - 64}), rK)
                    mstore(add(B, {P - 32}), {lg})
                    mcopy(add(B, {P}), add(tw, o), nb)
                    if iszero(staticcall(gas(), 0x20, add(B, {P - 96}), {96 + 2 * V}, add(B, {T}), {V})) {{ revert(0, 0) }}
                }}
            }}
            mstore(B, 0x2a)
            mstore(add(B, 32), {Q})
            mstore(add(B, 64), {lg})
            if iszero(staticcall(gas(), 0x20, B, {96 + 2 * V}, add(B, {P}), {V})) {{ revert(0, 0) }}
            mstore(add(B, {P - 96}), 0x2b)
            mstore(add(B, {P - 64}), {Q})
            mstore(add(B, {P - 32}), add(s, {lm}))
            switch eq(s, 7)
            case 1 {{
                if iszero(staticcall(gas(), 0x20, add(B, {P - 96}), {96 + V}, add(B, {D}), {V // 2})) {{ revert(0, 0) }}
                mstore(add(B, {P - 96}), 0x2d)
                if iszero(staticcall(gas(), 0x20, add(B, {P - 96}), {96 + V}, add(B, {D + V // 2}), {V // 2})) {{ revert(0, 0) }}
            }}
            default {{
                // sums then diffs; swapped on s = 2, 1, 0 (flip of coefficient bit s)
                let o1 := add(B, {S})
                let o2 := add(B, {Dd})
                if lt(s, 3) {{
                    o1 := add(B, {Dd})
                    o2 := add(B, {S})
                }}
                if iszero(staticcall(gas(), 0x20, add(B, {P - 96}), {96 + V}, o1, {V // 2})) {{ revert(0, 0) }}
                mstore(add(B, {P - 96}), 0x2d)
                if iszero(staticcall(gas(), 0x20, add(B, {P - 96}), {96 + V}, o2, {V // 2})) {{ revert(0, 0) }}
                mstore(add(B, {S - 96}), 0x54)
                mstore(add(B, {S - 64}), or(2, shl(16, shl(add(s, {lm}), 1))))
                mstore(add(B, {S - 32}), {lg})
                if iszero(staticcall(gas(), 0x20, add(B, {S - 96}), {96 + 2 * V}, add(B, {D}), {V})) {{ revert(0, 0) }}
            }}
        }}
    }}
}}
"""


def ntt_inv(m, im):
    lm = m.bit_length() - 1; L = lay(m); V = L["V"]; N = N0 * m; lg = 8 + lm
    D, T, P, S = L["D"], L["T"], L["P"], L["S"]
    off, nb, kk = p16([o for o, _, _ in im]), p16([b for _, b, _ in im]), p16([c for _, _, c in im])
    return f"""/// @dev inverse NTT (n^-1 folded) of m = {m} interleaved polynomials at B+{D}, in place,
///      input in the key-word order, output in coefficient order; the twiddles of a layer are
///      REPEATed first, staged in the merged / twiddle slots
function _vdNttInv{m}(uint256 B, uint256 tw) view {{
    assembly ("memory-safe") {{
        for {{ let s := 0 }} lt(s, 8) {{ s := add(s, 1) }} {{
            {{
                let o := and(shr(shl(4, s), {off}), 0xffff)
                let nb := and(shr(shl(4, s), {nb}), 0xffff)
                let rK := and(shr(shl(4, s), {kk}), 0xffff)
                switch eq(rK, {N})
                case 1 {{ mcopy(add(B, {S}), add(tw, o), nb) }}
                default {{
                    mstore(add(B, {P - 96}), 0x52)
                    mstore(add(B, {P - 64}), rK)
                    mstore(add(B, {P - 32}), {lg})
                    mcopy(add(B, {P}), add(tw, o), nb)
                    if iszero(staticcall(gas(), 0x20, add(B, {P - 96}), {96 + 2 * V}, add(B, {S}), {V})) {{ revert(0, 0) }}
                }}
            }}
            mstore(B, 0x2b)
            mstore(add(B, 32), {Q})
            mstore(add(B, 64), add(s, {lm}))
            switch eq(s, 7)
            case 1 {{
                if iszero(staticcall(gas(), 0x20, B, {96 + V}, add(B, {P}), {V // 2})) {{ revert(0, 0) }}
                mstore(B, 0x2d)
                if iszero(staticcall(gas(), 0x20, B, {96 + V}, add(B, {P + V // 2}), {V // 2})) {{ revert(0, 0) }}
            }}
            default {{
                if iszero(staticcall(gas(), 0x20, B, {96 + V}, add(B, {T}), {V // 2})) {{ revert(0, 0) }}
                mstore(B, 0x2d)
                if iszero(staticcall(gas(), 0x20, B, {96 + V}, add(B, {T + V // 2}), {V // 2})) {{ revert(0, 0) }}
                mstore(add(B, {T - 96}), 0x54)
                mstore(add(B, {T - 64}), or(2, shl(16, shl(add(s, {lm}), 1))))
                mstore(add(B, {T - 32}), {lg})
                if iszero(staticcall(gas(), 0x20, add(B, {T - 96}), {96 + 2 * V}, add(B, {P}), {V})) {{ revert(0, 0) }}
            }}
            mstore(add(B, {P - 96}), 0x2a)
            mstore(add(B, {P - 64}), {Q})
            mstore(add(B, {P - 32}), {lg})
            if iszero(staticcall(gas(), 0x20, add(B, {P - 96}), {96 + 2 * V}, add(B, {D}), {V})) {{ revert(0, 0) }}
        }}
    }}
}}
"""


def core2(name, lvl, k, l, mf, mi, masks_len, c_sep):
    """k rows, l columns. mf: forward batch (z, and c at index l unless c_sep), mi: inverse batch."""
    lp = 1 << (l - 1).bit_length(); kp = 1 << (k - 1).bit_length()
    assert kp == mi and (c_sep or mf >= l + 1)
    KB = 1024
    Lf, Li = lay(mf), lay(mi)
    # X + 0: conversion buffer [hdr | IDX | poly]; X + A0: main area; (44) X + C0: m = 1 area
    CV_H, CV, CVP = 0, 96, 2144
    A0 = 4192
    # phase 2, A-relative
    ZB_H = 0; AROW = 96; ZB = AROW + lp * KB
    WS_H = ZB + lp * KB; WS = WS_H + 96; CT = WS + kp * KB
    T1_H = CT + kp * KB; T1 = T1_H + 96; CTL = T1 + kp * KB
    PR_H = T1_H; PR = PR_H + 96                     # the ADD tree reuses the t1 slots (dead by then)
    Qs = []; q0 = PR + lp * KB; size = lp * KB
    while size > 2 * KB:
        size //= 2; Qs.append((q0, q0 + 96, size)); q0 += 96 + size
    p2 = max(CTL + kp * KB, q0) + 32
    Asz = max(Lf["size"], Li["size"], p2)
    C0 = A0 + Asz
    TOTAL = C0 + (lay(1)["size"] if c_sep else 0)
    a = lambda off: f"add(X, {A0 + off})"
    lgP = (lp * 256).bit_length() - 1
    lgF = (mf * 256).bit_length() - 1; lgI = (mi * 256).bit_length() - 1
    zl = []
    if not c_sep and mf > l + 1:
        zl.append(f"calldatacopy({a(Lf['T'] + (l + 1) * KB)}, calldatasize(), {(mf - l - 1) * KB})")
    if lp > l:
        zl.append(f"calldatacopy({a(AROW + l * KB)}, calldatasize(), {(lp - l) * KB})")
    if kp > k:
        zl.append(f"calldatacopy({a(T1 + k * KB)}, calldatasize(), {(kp - k) * KB})")
    zero_lines = "\n        ".join(zl) if zl else "// no padding"
    o = []
    o.append(f"""/// @notice second stage of ML-DSA (k = {k}, l = {l}) through VECOP, in place of the repo's
///         dilithiumCore2Calldata of this parameter set: same inputs (calldata key, packed z,
///         packed c, hint masks) and output (w1Encode of UseHint). Scratch: {TOTAL} bytes.
function {name}(bytes calldata key, uint256[][] memory zp, uint256[] memory c, uint256[{masks_len}] memory hintMasks)
    view
    returns (bytes memory wPrimeBytes)
{{
    if (c.length != 64 || zp.length != {l}) revert VdBadLength();
    bytes memory tabs = _VD_TABLES;
    uint256 X;
    uint256 tw;
    assembly ("memory-safe") {{
        X := mload(0x40)
        mstore(0x40, add(X, {TOTAL}))
        tw := add(tabs, 32)
        mcopy(add(X, {CV}), add(tw, _VD_IDXZ), 2048)
        mstore(add(X, {CV_H}), 0x50)
        mstore(add(X, {CV_H + 32}), 0)
        mstore(add(X, {CV_H + 64}), 9)
    }}
    // z_j to coefficient order, one polynomial per KB in the twiddle / products slots
    for (uint256 j = 0; j < {l}; j++) {{
        uint256[] memory zj = zp[j];
        if (zj.length != 64) revert VdBadLength();
        assembly ("memory-safe") {{
            mcopy(add(X, {CVP}), add(zj, 32), 2048)
            if iszero(staticcall(gas(), 0x20, add(X, {CV_H}), 4192, add({a(Lf['T'])}, shl(10, j)), 2048)) {{ revert(0, 0) }}
        }}
    }}
    assembly ("memory-safe") {{
        mcopy(add(X, {CVP}), add(c, 32), 2048)""")
    if c_sep:
        L1 = lay(1)
        o.append(f"""        // c alone through the m = 1 transform
        if iszero(staticcall(gas(), 0x20, add(X, {CV_H}), 4192, add(X, {C0 + L1['D']}), 2048)) {{ revert(0, 0) }}
    }}
    _vdNttFwd1(X + {C0}, tw);
    assembly ("memory-safe") {{
        // blocked -> interleaved (RESHAPE K = {mf})
        mstore({a(Lf['T'] - 96)}, 0x48)
        mstore({a(Lf['T'] - 64)}, {mf})
        mstore({a(Lf['T'] - 32)}, {lgF})
        if iszero(staticcall(gas(), 0x20, {a(Lf['T'] - 96)}, {96 + 2 * mf * KB}, {a(Lf['D'])}, {mf * KB})) {{ revert(0, 0) }}
    }}""")
    else:
        o.append(f"""        // c in the batch after the {l} columns (the {mf - l - 1} others zeroed below)
        if iszero(staticcall(gas(), 0x20, add(X, {CV_H}), 4192, {a(Lf['T'] + l * KB)}, 2048)) {{ revert(0, 0) }}
        {zero_lines if mf > l + 1 else ''}
        // blocked -> interleaved (RESHAPE K = {mf})
        mstore({a(Lf['T'] - 96)}, 0x48)
        mstore({a(Lf['T'] - 64)}, {mf})
        mstore({a(Lf['T'] - 32)}, {lgF})
        if iszero(staticcall(gas(), 0x20, {a(Lf['T'] - 96)}, {96 + 2 * mf * KB}, {a(Lf['D'])}, {mf * KB})) {{ revert(0, 0) }}
    }}""")
    zl2 = [x for x in zl if "Lf" not in x and str(A0 + Lf['T'] + (l + 1) * KB) not in x]
    o.append(f"""    _vdNttFwd{mf}(X + {A0}, tw);
    assembly ("memory-safe") {{
        // interleaved -> blocked (RESHAPE K = 256) into the second operand of the row MUL
        mstore({a(Lf['D'] - 96)}, 0x48)
        mstore({a(Lf['D'] - 64)}, 256)
        mstore({a(Lf['D'] - 32)}, {lgF})
        if iszero(staticcall(gas(), 0x20, {a(Lf['D'] - 96)}, {96 + 2 * mf * KB}, {a(ZB)}, {mf * KB})) {{ revert(0, 0) }}
        {chr(10).join('        ' + x for x in zl2).strip()}
        // c t1 for the {k} rows at once into CT (rows {k}..{kp - 1} stay zero)
        let kp := key.offset
        for {{ let i := 0 }} lt(i, {k}) {{ i := add(i, 1) }} {{
            calldatacopy(add({a(T1)}, shl(10, i)), add(kp, add(mul(add({k * l}, i), 1056), 32)), 1024)
            mcopy(add({a(CTL)}, shl(10, i)), {(f"add(X, {C0 + lay(1)['D']})" if c_sep else a(ZB + l * KB))}, 1024)
        }}
        mstore({a(T1_H)}, 0x2a)
        mstore({a(T1_H + 32)}, {Q})
        mstore({a(T1_H + 64)}, {lgI})
        if iszero(staticcall(gas(), 0x20, {a(T1_H)}, {96 + 2 * kp * KB}, {a(CT)}, {kp * KB})) {{ revert(0, 0) }}
        for {{ let i := 0 }} lt(i, {k}) {{ i := add(i, 1) }} {{
            // A_i: {l} polynomials of 1,024 bytes, each after its 32-byte length word
            for {{ let j := 0 }} lt(j, {l}) {{ j := add(j, 1) }} {{
                calldatacopy(add({a(AROW)}, shl(10, j)), add(kp, add(mul(add(mul(i, {l}), j), 1056), 32)), 1024)
            }}
            mstore({a(ZB_H)}, 0x2a)
            mstore({a(ZB_H + 32)}, {Q})
            mstore({a(ZB_H + 64)}, {lgP})
            if iszero(staticcall(gas(), 0x20, {a(ZB_H)}, {96 + 2 * lp * KB}, {a(PR)}, {lp * KB})) {{ revert(0, 0) }}""")
    chain = [(PR_H, lp * KB)] + [(qh, qsz) for (qh, qd, qsz) in Qs]
    for t in range(len(chain)):
        h, sz = chain[t]
        dst = a(chain[t + 1][0] + 96) if t + 1 < len(chain) else f"add({a(WS)}, shl(10, i))"
        o.append(f"""            mstore({a(h)}, 0x2b)
            mstore({a(h + 32)}, {Q})
            mstore({a(h + 64)}, {lgP - 1 - t})
            if iszero(staticcall(gas(), 0x20, {a(h)}, {96 + sz}, {dst}, {sz // 2})) {{ revert(0, 0) }}""")
    wz = f"calldatacopy({a(WS + k * KB)}, calldatasize(), {(kp - k) * KB})" if kp > k else "// all rows used"
    o.append(f"""        }}
        {wz}
        // rows minus c t1, then blocked -> interleaved for the inverse (RESHAPE K = {mi})
        mstore({a(WS_H)}, 0x2d)
        mstore({a(WS_H + 32)}, {Q})
        mstore({a(WS_H + 64)}, {lgI})
        if iszero(staticcall(gas(), 0x20, {a(WS_H)}, {96 + 2 * kp * KB}, {a(WS)}, {kp * KB})) {{ revert(0, 0) }}
        mstore({a(WS_H)}, 0x48)
        mstore({a(WS_H + 32)}, {mi})
        if iszero(staticcall(gas(), 0x20, {a(WS_H)}, {96 + 2 * kp * KB}, {a(Li['D'])}, {kp * KB})) {{ revert(0, 0) }}
    }}""")
    UP = vusehint.params(lvl)
    V = 4 * UP["N"]; assert UP["N"] == mi * 256
    R, E, KK, LT = TOTAL - 4 * V, TOTAL - 3 * V, TOTAL - 2 * V, TOTAL - V
    Z = TOTAL - 5 * V
    assert Z - 96 >= 2144, "UseHint area meets the WHERE pattern"
    lutv = vusehint.lut(lvl)
    ktw = vusehint.ktile(lvl)
    TP = 32 * (UP["P"] // 4)                     # bytes of one period of the pattern
    words = [int.from_bytes(b"".join(x.to_bytes(4, "big") for x in ktw[8 * t:8 * t + 8]), "big") for t in range(TP // 32)]
    TILE = "\n        ".join(f"mstore(add(X, {96 + 32 * t}), {hex(w)})" for t, w in enumerate(words))
    tl = [f"mcopy(add(X, {96 + 32 * TP}), add(X, 96), {32 * TP})"] if TP == 32 else []
    TILE_LAST = "\n        ".join(tl) if tl else "// 2,048 bytes"
    assert 96 + (64 if TP == 32 else 32) * TP == 96 + 2048
    folds = []; n = UP["N"]; last = UP["N"] // UP["P"]
    while n > last:
        n //= 2
        dst = "add(wPrimeBytes, 32)" if (n == last and lvl != 44) else f"add(X, {R})"
        folds.append(f"        if iszero(staticcall(gas(), 0x20, add(X, {R - 96}), {96 + 8 * n}, {dst}, {4 * n})) {{ revert(0, 0) }}")
    if lvl == 44:
        PACK = f"""        // [00 b0 b1 b2] lanes -> 768 bytes: three SWAR merges per word of eight lanes
        let o := add(wPrimeBytes, 32)
        for {{ let p := add(X, {R}) }} lt(p, add(X, {R + 1024})) {{ p := add(p, 32) }} {{
            let x := mload(p)
            x := or(shr(8, and(x, 0xffffffff00000000ffffffff00000000ffffffff00000000ffffffff00000000)), and(x, 0x00000000ffffffff00000000ffffffff00000000ffffffff00000000ffffffff))
            x := or(shr(16, and(x, 0xffffffffffffffff0000000000000000ffffffffffffffff0000000000000000)), and(x, 0x0000000000000000ffffffffffffffff0000000000000000ffffffffffffffff))
            x := or(shr(32, and(x, 0xffffffffffffffffffffffffffffffff00000000000000000000000000000000)), and(x, 0x00000000000000000000000000000000ffffffffffffffffffffffffffffffff))
            mstore(o, shl(64, x))
            o := add(o, 24)
        }}
"""
        UH, ALLOC, OUTLEN = "_VD_UH44", 800, 768
    else:
        PACK = ""
        UH, ALLOC, OUTLEN = "_VD_UH6587", 1024, 128 * k
    FOLDS = "\n".join(folds)
    LUTB = 4 * len(lutv)
    o.append(f"""    _vdNttInv{mi}(X + {A0}, tw);
    bytes memory lut = {UH};
    wPrimeBytes = new bytes({ALLOC});
    assembly ("memory-safe") {{
        // FIPS 204 UseHint then w1Encode (vusehint.py): u = ceil(r / g2), idx = (g2 u + 2f + h)
        // mod {UP['M']} = {UP['c']} u + 2f + h, LUT[idx] = the w1 value at its bits in the lane of its group
        // of {UP['P']} coefficients, then the group sums
        function rev256(x) -> y {{
            y := or(and(shr(1, x), 0x5555555555555555555555555555555555555555555555555555555555555555), shl(1, and(x, 0x5555555555555555555555555555555555555555555555555555555555555555)))
            y := or(and(shr(2, y), 0x3333333333333333333333333333333333333333333333333333333333333333), shl(2, and(y, 0x3333333333333333333333333333333333333333333333333333333333333333)))
            y := or(and(shr(4, y), 0x0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f), shl(4, and(y, 0x0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f)))
            y := or(and(shr(8, y), 0x00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff), shl(8, and(y, 0x00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff)))
            y := or(and(shr(16, y), 0x0000ffff0000ffff0000ffff0000ffff0000ffff0000ffff0000ffff0000ffff), shl(16, and(y, 0x0000ffff0000ffff0000ffff0000ffff0000ffff0000ffff0000ffff0000ffff)))
            y := or(and(shr(32, y), 0x00000000ffffffff00000000ffffffff00000000ffffffff00000000ffffffff), shl(32, and(y, 0x00000000ffffffff00000000ffffffff00000000ffffffff00000000ffffffff)))
            y := or(and(shr(64, y), 0x0000000000000000ffffffffffffffff0000000000000000ffffffffffffffff), shl(64, and(y, 0x0000000000000000ffffffffffffffff0000000000000000ffffffffffffffff)))
            y := or(shr(128, y), shl(128, y))
        }}
        mstore(wPrimeBytes, {OUTLEN})
        // interleaved -> blocked (RESHAPE K = 256): r at R
        mstore({a(0)}, 0x48)
        mstore({a(32)}, 256)
        mstore({a(64)}, {lgI})
        if iszero(staticcall(gas(), 0x20, {a(0)}, {96 + 2 * V}, add(X, {R}), {V})) {{ revert(0, 0) }}
        // K = 2f + h: WHERE (inBit {UP['lgP']}) per polynomial on the tiled [2f | 2f + 1] pattern at X + 96,
        // mask = hint mask with WHERE's bit order (lane j <-> bit 255 - j)
        {TILE}
        mcopy(add(X, {96 + TP}), add(X, 96), {TP})
        mcopy(add(X, {96 + 2 * TP}), add(X, 96), {2 * TP})
        mcopy(add(X, {96 + 4 * TP}), add(X, 96), {4 * TP})
        mcopy(add(X, {96 + 8 * TP}), add(X, 96), {8 * TP})
        mcopy(add(X, {96 + 16 * TP}), add(X, 96), {16 * TP})
        {TILE_LAST}
        mstore(X, 0x57)
        mstore(add(X, 64), {UP['lgP']})
        for {{ let i := 0 }} lt(i, {k}) {{ i := add(i, 1) }} {{
            mstore(add(X, 32), rev256(mload(add(hintMasks, shl(5, i)))))
            if iszero(staticcall(gas(), 0x20, X, 2144, add(X, add({KK}, shl(10, i))), 1024)) {{ revert(0, 0) }}
        }}
        // e = (0 - r) mod g2
        calldatacopy(add(X, {Z}), calldatasize(), {V})
        mstore(add(X, {Z - 96}), 0x2d)
        mstore(add(X, {Z - 64}), {UP['g2']})
        mstore(add(X, {Z - 32}), {lgI})
        if iszero(staticcall(gas(), 0x20, add(X, {Z - 96}), {96 + 2 * V}, add(X, {E}), {V})) {{ revert(0, 0) }}
        // s = r + e = g2 u
        mstore(add(X, {R - 96}), 0x2b)
        mstore(add(X, {R - 64}), 0)
        mstore(add(X, {R - 32}), {lgI})
        if iszero(staticcall(gas(), 0x20, add(X, {R - 96}), {96 + 2 * V}, add(X, {E}), {V})) {{ revert(0, 0) }}
        // idx = (s + K) mod M
        mstore(add(X, {E - 96}), 0x2b)
        mstore(add(X, {E - 64}), {UP['M']})
        mstore(add(X, {E - 32}), {lgI})
        if iszero(staticcall(gas(), 0x20, add(X, {E - 96}), {96 + 2 * V}, add(X, {KK}), {V})) {{ revert(0, 0) }}
        // out = LUT[idx]
        mcopy(add(X, {LT}), add(lut, 32), {LUTB})
        mstore(add(X, {KK - 96}), 0x50)
        mstore(add(X, {KK - 64}), 0)
        mstore(add(X, {KK - 32}), {lgI})
        if iszero(staticcall(gas(), 0x20, add(X, {KK - 96}), {96 + 2 * V}, add(X, {R}), {V})) {{ revert(0, 0) }}
        // sums of the {UP['P']} lanes of each group (ADD, inBit 0)
        mstore(add(X, {R - 96}), 0x2b)
        mstore(add(X, {R - 64}), 0)
        mstore(add(X, {R - 32}), 0)
{FOLDS}
{PACK}    }}
}}
""")
    return "\n".join(o)


def emit():
    blob, fm, im, oz = tables()
    o = [f"""// SPDX-License-Identifier: MIT
// Copyright (C) 2026 - ZKNOX
// License: This software is licensed under MIT License
// FILE: ZKNOX_NTT_dilithium_vecop.sol
// GENERATED by gen/gen_mldsa_vecop.py -- do not edit by hand.
//
// Second stage of ML-DSA verification (FIPS 204 Alg. 8: w = INTT(A z - c t1), UseHint,
// w1Encode) through VECOP (precompile 0x20), for ML-DSA-44 / 65 / 87, in place of
// ETHDILITHIUM's dilithiumCore2Calldata{{,65,87}}: same inputs, same output.
//   z, c    PERMUTE packed (4 x 64-bit lanes) -> u32 coefficient order, RESHAPE to interleaved
//           (lane = c * m + p), batched CT NTT (FIPS zetas) ending in the key-word order
//           (coefficient 8w + f at lane 8w + 7 - f), RESHAPE back to one poly per KB
//   A z     per row: CALLDATACOPY of A_i, MUL [A_i | z], ADD tree over the columns
//   c t1    MUL [t1 | c tiled], SUB from the row sums (all rows at once)
//   w       RESHAPE, batched GS INTT from the key-word order (1/n folded), RESHAPE
//   w1      UseHint + w1Encode: u = ceil(w / g2) by SUB mod g2 and ADD, (g2 u + 2f + h) mod M
//           = c u + 2f + h (g2 = c mod M; K = 2f + h from WHERE on the hint masks), PERMUTE
//           into a table of the w1 values at their bits, sums of the groups of 4 (44) or 8
//           coefficients (ADD, inBit 0); ML-DSA-44 lanes [00 b0 b1 b2] compacted in EVM
pragma solidity ^0.8.25;

error VdBadLength();

// forward sources (layers s = 7 .. 0), inverse sources (s = 0 .. 7), PERMUTE table of z and c
bytes constant _VD_TABLES = hex"{blob.hex()}";
uint256 constant _VD_IDXZ = {oz};

// UseHint + w1Encode lookup tables (vusehint.py): entry c * u + 2f + h
bytes constant _VD_UH44 = hex"{b"".join(x.to_bytes(4, "big") for x in vusehint.lut(44)).hex()}";
bytes constant _VD_UH6587 = hex"{b"".join(x.to_bytes(4, "big") for x in vusehint.lut(65)).hex()}";
"""]
    for m in (1, 4, 8):
        o.append(ntt_fwd(m, fm))
    for m in (4, 8):
        o.append(ntt_inv(m, im))
    o.append(core2("dilithiumCore2Vecop", 44, 4, 4, 4, 4, 4, True))
    o.append(core2("dilithiumCore2Vecop65", 65, 6, 5, 8, 8, 6, False))
    o.append(core2("dilithiumCore2Vecop87", 87, 8, 7, 8, 8, 8, False))
    return "\n".join(o)


if __name__ == "__main__":
    print(emit())
