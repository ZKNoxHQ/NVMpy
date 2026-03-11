// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title Chain8 — 8 chained VECOP precompile calls, double-buffer ping-pong
contract Chain8 {

    uint256 constant q = 12289;

    function chain8(uint256[] calldata a)
        external view
        returns (uint256 gasUsed, uint256[] memory out)
    {
        assembly ("memory-safe") {
            let n2 := a.length
            if or(lt(n2, 2), and(n2, 1)) { revert(0, 0) }

            // Store n2 at scratch 0x00 to free a stack slot
            mstore(0x00, n2)

            let B := mload(0x40)
            // totalIn = 160 + n2*4, allocate 2x
            mstore(0x40, add(B, shl(1, add(160, mul(n2, 4)))))

            // Write headers + pack + pingpong + unpack in scoped blocks
            // Only B survives across scopes. Read n2 from mload(0x00).

            // ── Headers ────────────────────────────────────────
            {
                let bit := 0
                let tmp := shr(1, mload(0x00))
                for { } gt(tmp, 1) { } { tmp := shr(1, tmp) bit := add(bit, 1) }

                mstore(B,           0x2b)
                mstore(add(B, 32),  q)
                mstore(add(B, 64),  bit)
                mstore(add(B, 96),  bit)
                mstore(add(B, 128), 0)

                let ti := add(160, mul(mload(0x00), 4))
                mstore(add(B, ti),           0x2b)
                mstore(add(add(B, ti), 32),  q)
                mstore(add(add(B, ti), 64),  bit)
                mstore(add(add(B, ti), 96),  bit)
                mstore(add(add(B, ti), 128), 0)
            }

            // ── Pack ───────────────────────────────────────────
            {
                let cd := a.offset
                let nW := shr(3, mload(0x00))
                for { let i := 0 } lt(i, nW) { i := add(i, 1) } {
                    let b := mul(i, 256)
                    let w := shl(224, and(calldataload(add(cd, b)), 0xffffffff))
                    w := or(w, shl(192, and(calldataload(add(cd, add(b,  32))), 0xffffffff)))
                    w := or(w, shl(160, and(calldataload(add(cd, add(b,  64))), 0xffffffff)))
                    w := or(w, shl(128, and(calldataload(add(cd, add(b,  96))), 0xffffffff)))
                    w := or(w, shl( 96, and(calldataload(add(cd, add(b, 128))), 0xffffffff)))
                    w := or(w, shl( 64, and(calldataload(add(cd, add(b, 160))), 0xffffffff)))
                    w := or(w, shl( 32, and(calldataload(add(cd, add(b, 192))), 0xffffffff)))
                    w := or(w,          and(calldataload(add(cd, add(b, 224))), 0xffffffff))
                    mstore(add(add(B, 160), shl(5, i)), w)
                }
            }
            // handle remainder separately to keep stack shallow
            {
                let rem := and(mload(0x00), 7)
                if rem {
                    let nW := shr(3, mload(0x00))
                    let cd := a.offset
                    let b  := mul(nW, 256)
                    let w  := 0
                    for { let j := 0 } lt(j, rem) { j := add(j, 1) } {
                        w := or(w, shl(sub(224, shl(5, j)),
                            and(calldataload(add(cd, add(b, mul(j, 32)))), 0xffffffff)))
                    }
                    mstore(add(add(B, 160), shl(5, nW)), w)
                }
            }

            // ── Ping-pong ──────────────────────────────────────
            {
                let ti  := add(160, mul(mload(0x00), 4))
                let src := B
                let dst := add(B, ti)
                let g0  := gas()
                for { let c := 0 } lt(c, 8) { c := add(c, 1) } {
                    if iszero(staticcall(gas(), 0x20, src, ti, add(dst, 160), mul(mload(0x00), 4))) {
                        revert(0, 0)
                    }
                    let t := src
                    src := dst
                    dst := t
                }
                gasUsed := sub(g0, gas())

                // Save src for unpack
                mstore(0x20, src)
            }

            // ── Unpack ─────────────────────────────────────────
            {
                let nn := mload(0x00)
                out := mload(0x40)
                mstore(out, nn)
                mstore(0x40, add(add(out, 32), mul(nn, 32)))
                let rd := add(mload(0x20), 160)
                let nW := shr(3, nn)
                for { let i := 0 } lt(i, nW) { i := add(i, 1) } {
                    let w := mload(add(rd, shl(5, i)))
                    let b := mul(i, 256)
                    let d := add(out, 32)
                    mstore(add(d, b),              and(shr(224, w), 0xffffffff))
                    mstore(add(d, add(b,  32)),    and(shr(192, w), 0xffffffff))
                    mstore(add(d, add(b,  64)),    and(shr(160, w), 0xffffffff))
                    mstore(add(d, add(b,  96)),    and(shr(128, w), 0xffffffff))
                    mstore(add(d, add(b, 128)),    and(shr( 96, w), 0xffffffff))
                    mstore(add(d, add(b, 160)),    and(shr( 64, w), 0xffffffff))
                    mstore(add(d, add(b, 192)),    and(shr( 32, w), 0xffffffff))
                    mstore(add(d, add(b, 224)),    and(w, 0xffffffff))
                }
            }
            {
                let rem := and(mload(0x00), 7)
                if rem {
                    let nW := shr(3, mload(0x00))
                    let rd := add(mload(0x20), 160)
                    let w  := mload(add(rd, shl(5, nW)))
                    let b  := mul(nW, 256)
                    for { let j := 0 } lt(j, rem) { j := add(j, 1) } {
                        mstore(add(add(out, 32), add(b, mul(j, 32))),
                            and(shr(sub(224, shl(5, j)), w), 0xffffffff))
                    }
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
