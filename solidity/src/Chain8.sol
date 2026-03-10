// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title Chain8 — 8 chained VECOP precompile calls, double-buffer ping-pong
/// @notice Two full input buffers (header+data each). Output of call k writes
///         directly into the data zone of the other buffer → zero copy.
contract Chain8 {

    uint256 constant q = 12289;

    function chain8(uint256[] calldata a)
        external view
        returns (uint256 gasUsed, uint256[] memory out)
    {
        uint256 n2 = a.length;
        require(n2 >= 2 && n2 % 2 == 0, "bad len");
        uint256 N = n2 / 2;

        uint256 bit;
        { uint256 tmp = N; while (tmp > 1) { tmp >>= 1; bit++; } }

        assembly ("memory-safe") {
            let packedLen := mul(n2, 4)
            let totalIn   := add(160, packedLen)

            // ── Two identical buffers: [header 160][data packedLen] ──
            let buf0 := mload(0x40)
            let buf1 := add(buf0, totalIn)
            mstore(0x40, add(buf1, totalIn))

            // Header buf0
            mstore(buf0,           0x2b)   // ADD
            mstore(add(buf0, 32),  q)
            mstore(add(buf0, 64),  bit)
            mstore(add(buf0, 96),  bit)
            mstore(add(buf0, 128), 0)
            // Header buf1 (identical)
            mstore(buf1,           0x2b)
            mstore(add(buf1, 32),  q)
            mstore(add(buf1, 64),  bit)
            mstore(add(buf1, 96),  bit)
            mstore(add(buf1, 128), 0)

            // ── Pack calldata → buf0 data zone ──────────────────────
            let data0  := add(buf0, 160)
            let cdBase := a.offset
            let nW     := shr(3, n2)
            let rem    := and(n2, 7)

            for { let i := 0 } lt(i, nW) { i := add(i, 1) } {
                let b := mul(i, 256)
                let w := shl(224, and(calldataload(add(cdBase, b)),              0xffffffff))
                w := or(w, shl(192, and(calldataload(add(cdBase, add(b, 32))),   0xffffffff)))
                w := or(w, shl(160, and(calldataload(add(cdBase, add(b, 64))),   0xffffffff)))
                w := or(w, shl(128, and(calldataload(add(cdBase, add(b, 96))),   0xffffffff)))
                w := or(w, shl(96,  and(calldataload(add(cdBase, add(b, 128))),  0xffffffff)))
                w := or(w, shl(64,  and(calldataload(add(cdBase, add(b, 160))),  0xffffffff)))
                w := or(w, shl(32,  and(calldataload(add(cdBase, add(b, 192))),  0xffffffff)))
                w := or(w,          and(calldataload(add(cdBase, add(b, 224))),  0xffffffff))
                mstore(add(data0, shl(5, i)), w)
            }
            if rem {
                let b := mul(nW, 256)
                let w := 0
                for { let j := 0 } lt(j, rem) { j := add(j, 1) } {
                    let sh := sub(224, shl(5, j))
                    w := or(w, shl(sh, and(calldataload(add(cdBase, add(b, mul(j, 32)))), 0xffffffff)))
                }
                mstore(add(data0, shl(5, nW)), w)
            }

            // ── Ping-pong: 8 staticcalls, zero stores ───────────────
            let src := buf0
            let dst := buf1

            let g0 := gas()

            for { let c := 0 } lt(c, 8) { c := add(c, 1) } {
                if iszero(staticcall(gas(), 0x20, src, totalIn, add(dst, 160), packedLen)) {
                    revert(0, 0)
                }
                let tmp := src
                src := dst
                dst := tmp
            }

            gasUsed := sub(g0, gas())

            // ── Unpack from src (last write target) ─────────────────
            let rd := add(src, 160)
            out := mload(0x40)
            mstore(out, n2)
            let oD := add(out, 32)
            mstore(0x40, add(oD, mul(n2, 32)))

            for { let i := 0 } lt(i, nW) { i := add(i, 1) } {
                let w := mload(add(rd, shl(5, i)))
                let b := mul(i, 256)
                mstore(add(oD, b),              and(shr(224, w), 0xffffffff))
                mstore(add(oD, add(b, 32)),     and(shr(192, w), 0xffffffff))
                mstore(add(oD, add(b, 64)),     and(shr(160, w), 0xffffffff))
                mstore(add(oD, add(b, 96)),     and(shr(128, w), 0xffffffff))
                mstore(add(oD, add(b, 128)),    and(shr(96, w), 0xffffffff))
                mstore(add(oD, add(b, 160)),    and(shr(64, w), 0xffffffff))
                mstore(add(oD, add(b, 192)),    and(shr(32, w), 0xffffffff))
                mstore(add(oD, add(b, 224)),    and(w, 0xffffffff))
            }
            if rem {
                let w := mload(add(rd, shl(5, nW)))
                let b := mul(nW, 256)
                for { let j := 0 } lt(j, rem) { j := add(j, 1) } {
                    let sh := sub(224, shl(5, j))
                    mstore(add(oD, add(b, mul(j, 32))), and(shr(sh, w), 0xffffffff))
                }
            }
        }
    }

    function gasChain8() external view returns (uint256) {
        uint256[] memory a = new uint256[](1024);
        for (uint256 i = 0; i < 1024; i++) a[i] = (i * 37 + 5) % q;
        (uint256 g, ) = this.chain8(a);
        return g;
    }
}
