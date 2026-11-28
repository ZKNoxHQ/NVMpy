#!/usr/bin/env python3
"""Emits the VECOP Falcon NTT (forward CT, inverse GS with 1/n folded) as Solidity free
functions for n = 2^k, generalising ZKNOX_NTT_NVMpy_Fast (n = 512) of NVMpy. Algorithm and
tables are those of vntt.py (checked there on the VECOP mirror).

Scratch layout relative to B (V = 4n bytes, one vector):
  D = 2144 data (header at 2048) | T = D+V twiddles / key | P = T+V products / merged
  S = P+V sums, S+V/2 diffs | R = S+V+160 REPEAT header, R+96 REPEAT source (2V)
Tables (forward sources then inverse sources) come from a `bytes constant` copied to memory
(mode const) or from a table contract by EXTCODECOPY (mode ext, code offset 1).
"""
import sys
from vntt import tables, fwd_sources, inv_sources, q


def layout(n):
    V = 4 * n
    D = V + 96; T = D + V; P = T + V; S = P + V; Dd = S + V // 2; R = S + V + 160; Rs = R + 96
    return dict(V=V, D=D, T=T, P=P, S=S, Dd=Dd, R=R, Rs=Rs, size=Rs + 2 * V + 32)


def blob_and_meta(n, g):
    """forward slots (layer 0..k-1) then inverse slots (s = 0..k-1); returns bytes, metas"""
    k = n.bit_length() - 1
    psi, psii = tables(n, g)
    blob = b""; fw = []; iv = []
    for src in fwd_sources(psi, n):
        slot = len(src)
        fw.append((len(blob), slot * 4, len(src)))
        blob += b"".join(x.to_bytes(4, "big") for x in src + [0] * (slot - len(src)))
    for s, src in enumerate(inv_sources(psii, n)):
        if s == k - 1:
            ninv = pow(n, -1, q); src = [ninv, ninv * psii[1] % q]
        slot = len(src)
        iv.append((len(blob), slot * 4, len(src)))
        blob += b"".join(x.to_bytes(4, "big") for x in src + [0] * (slot - len(src)))
    return blob, fw, iv


def pack16(vals):
    assert all(0 <= v < 65536 for v in vals)
    return "0x" + format(sum(v << (16 * i) for i, v in enumerate(vals)), "x")


def pack8(vals):
    assert all(0 <= v < 256 for v in vals)
    return "0x" + format(sum(v << (8 * i) for i, v in enumerate(vals)), "x")


def emit(n, g, name, mode, base=0):
    """mode const: tables from memory pointer `tw`; mode ext: extcodecopy(tb, ., base + off, .)"""
    pad = mode == "const"
    k = n.bit_length() - 1
    L = layout(n); V = L["V"]
    blob, fw, iv = blob_and_meta(n, g)
    lg = k
    def cp(dst, off, nbytes):
        if mode == "const":
            return f"mcopy({dst}, add(tw, {off}), {nbytes})"
        return f"extcodecopy(tb, {dst}, add({base}, {off}), {nbytes})"
    fw_off = pack16([o for o, _, _ in fw]); fw_by = pack16([b for _, b, _ in fw]); fw_k = pack16([c for _, _, c in fw])
    iv_off = pack16([o for o, _, _ in iv]); iv_by = pack16([b for _, b, _ in iv]); iv_k = pack16([c for _, _, c in iv])
    D, T, P, S, Dd, R, Rs = L["D"], L["T"], L["P"], L["S"], L["Dd"], L["R"], L["Rs"]
    sig = f"(uint256 B, address tb)" if mode == "ext" else "(uint256 B, uint256 tw)"
    out = []
    out.append(f"""/// @dev forward NTT (n = {n}) of the u32 BE lanes at B+{D}, in place: CT layers s = {k-1} .. 0,
///      twiddles REPEATed from [1, psi_rev[m+i]] (m = 2^layer), sums and diffs merged by STACK
///      (identity at s = {k-1})
function {name}Fwd{sig} view {{
    assembly ("memory-safe") {{
        mstore(add(B, {D - 96}), 0x2a)
        mstore(add(B, {D - 64}), {q})
        mstore(add(B, {D - 32}), {lg})
        for {{ let layer := 0 }} lt(layer, {k}) {{ layer := add(layer, 1) }} {{
            let s := sub({k - 1}, layer)
            {{
                let off := and(shr(shl(4, layer), {fw_off}), 0xffff)
                let nb := and(shr(shl(4, layer), {fw_by}), 0xffff)
                let rK := and(shr(shl(4, layer), {fw_k}), 0xffff)
                switch eq(rK, {n})
                case 1 {{ {cp(f"add(B, {T})", "off", "nb")} }}
                default {{
                    mstore(add(B, {R}), 0x52)
                    mstore(add(B, {R + 32}), rK)
                    mstore(add(B, {R + 64}), {lg})
                    {cp(f"add(B, {Rs})", "off", "nb")}
                    if iszero(staticcall(gas(), 0x20, add(B, {R}), {96 + 2 * V}, add(B, {T}), {V})) {{ revert(0, 0) }}
                }}
            }}
            // MUL [data | twiddles] -> products
            if iszero(staticcall(gas(), 0x20, add(B, {D - 96}), {96 + 2 * V}, add(B, {P}), {V})) {{ revert(0, 0) }}
            mstore(add(B, {P - 96}), 0x2b)
            mstore(add(B, {P - 64}), {q})
            mstore(add(B, {P - 32}), s)
            switch eq(s, {k - 1})
            case 1 {{
                if iszero(staticcall(gas(), 0x20, add(B, {P - 96}), {96 + V}, add(B, {D}), {V // 2})) {{ revert(0, 0) }}
                mstore(add(B, {P - 96}), 0x2d)
                if iszero(staticcall(gas(), 0x20, add(B, {P - 96}), {96 + V}, add(B, {D + V // 2}), {V // 2})) {{ revert(0, 0) }}
            }}
            default {{
                if iszero(staticcall(gas(), 0x20, add(B, {P - 96}), {96 + V}, add(B, {S}), {V // 2})) {{ revert(0, 0) }}
                mstore(add(B, {P - 96}), 0x2d)
                if iszero(staticcall(gas(), 0x20, add(B, {P - 96}), {96 + V}, add(B, {Dd}), {V // 2})) {{ revert(0, 0) }}
                mstore(add(B, {S - 96}), 0x54)
                mstore(add(B, {S - 64}), or(2, shl(16, shl(s, 1))))
                mstore(add(B, {S - 32}), {lg})
                if iszero(staticcall(gas(), 0x20, add(B, {S - 96}), {96 + 2 * V}, add(B, {D}), {V})) {{ revert(0, 0) }}
            }}
        }}
    }}
}}
""")
    out.append(f"""/// @dev inverse NTT (n = {n}, scaled by n^-1) of the lanes at B+{D}, in place: GS layers
///      s = 0 .. {k-1}, sums and diffs merged by STACK then multiplied by the REPEATed
///      [1, psi_inv_rev[m+i]]; at s = {k-1} the merge is the identity and the twiddles carry n^-1
function {name}Inv{sig} view {{
    assembly ("memory-safe") {{
        mstore(add(B, {D - 64}), {q})
        for {{ let s := 0 }} lt(s, {k}) {{ s := add(s, 1) }} {{
            mstore(add(B, {D - 96}), 0x2b)
            mstore(add(B, {D - 32}), s)
            switch eq(s, {k - 1})
            case 1 {{
                if iszero(staticcall(gas(), 0x20, add(B, {D - 96}), {96 + V}, add(B, {P}), {V // 2})) {{ revert(0, 0) }}
                mstore(add(B, {D - 96}), 0x2d)
                if iszero(staticcall(gas(), 0x20, add(B, {D - 96}), {96 + V}, add(B, {P + V // 2}), {V // 2})) {{ revert(0, 0) }}
            }}
            default {{
                if iszero(staticcall(gas(), 0x20, add(B, {D - 96}), {96 + V}, add(B, {T}), {V // 2})) {{ revert(0, 0) }}
                mstore(add(B, {D - 96}), 0x2d)
                if iszero(staticcall(gas(), 0x20, add(B, {D - 96}), {96 + V}, add(B, {T + V // 2}), {V // 2})) {{ revert(0, 0) }}
                mstore(add(B, {T - 96}), 0x54)
                mstore(add(B, {T - 64}), or(2, shl(16, shl(s, 1))))
                mstore(add(B, {T - 32}), {lg})
                if iszero(staticcall(gas(), 0x20, add(B, {T - 96}), {96 + 2 * V}, add(B, {P}), {V})) {{ revert(0, 0) }}
            }}
            {{
                let off := and(shr(shl(4, s), {iv_off}), 0xffff)
                let nb := and(shr(shl(4, s), {iv_by}), 0xffff)
                let rK := and(shr(shl(4, s), {iv_k}), 0xffff)
                switch eq(rK, {n})
                case 1 {{ {cp(f"add(B, {S})", "off", "nb")} }}
                default {{
                    mstore(add(B, {R}), 0x52)
                    mstore(add(B, {R + 32}), rK)
                    mstore(add(B, {R + 64}), {lg})
                    {cp(f"add(B, {Rs})", "off", "nb")}
                    if iszero(staticcall(gas(), 0x20, add(B, {R}), {96 + 2 * V}, add(B, {S}), {V})) {{ revert(0, 0) }}
                }}
            }}
            mstore(add(B, {P - 96}), 0x2a)
            mstore(add(B, {P - 64}), {q})
            mstore(add(B, {P - 32}), {lg})
            if iszero(staticcall(gas(), 0x20, add(B, {P - 96}), {96 + 2 * V}, add(B, {D}), {V})) {{ revert(0, 0) }}
        }}
    }}
}}
""")
    return "\n".join(out), blob, L


if __name__ == "__main__":
    n = int(sys.argv[1]); mode = sys.argv[2]
    code, blob, L = emit(n, 49 if n == 512 else 7, f"_v{n}Ntt", mode)
    print(code); print("//", len(blob), L)
