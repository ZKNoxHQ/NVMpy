// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title Chain8_Opcode — 8 chained VECOP opcode (0x4c) via stub, double-buffer
contract Chain8_Opcode {

    uint256 constant q = 12289;

    bytes constant STUB_INITCODE =
        hex"6027600c60003960276000f3"
        hex"60203561010060003760e03560c03560a035608035606035600060203560004c506020356000f3";

    address public immutable stub;

    constructor() {
        bytes memory ic = STUB_INITCODE;
        address s;
        assembly { s := create(0, add(ic, 32), mload(ic)) }
        require(s != address(0), "stub deploy failed");
        stub = s;
    }

    function chain8(uint256[] calldata a)
        external
        returns (uint256 gasUsed, uint256[] memory out)
    {
        address _stub = stub;

        assembly ("memory-safe") {
            let n2 := a.length
            if or(lt(n2, 2), and(n2, 1)) { revert(0, 0) }

            // Spill n2 and _stub to scratch memory
            mstore(0x00, n2)

            let B := mload(0x40)
            // cdLen = 256 + n2*4, allocate 2x
            mstore(0x40, add(B, shl(1, add(256, mul(n2, 4)))))

            // ── Headers ────────────────────────────────────────
            {
                let bit := 0
                let tmp := shr(1, mload(0x00))
                for { } gt(tmp, 1) { } { tmp := shr(1, tmp) bit := add(bit, 1) }

                let pl := mul(mload(0x00), 4)
                mstore(B,              0)
                mstore(add(B, 32),     pl)
                mstore(add(B, 64),     0)
                mstore(add(B, 96),     bit)
                mstore(add(B, 128),    bit)
                mstore(add(B, 160),    0)
                mstore(add(B, 192),    0)
                mstore(add(B, 224),    q)

                let cl := add(256, pl)
                mstore(add(B, cl),              0)
                mstore(add(add(B, cl), 32),     pl)
                mstore(add(add(B, cl), 64),     0)
                mstore(add(add(B, cl), 96),     bit)
                mstore(add(add(B, cl), 128),    bit)
                mstore(add(add(B, cl), 160),    0)
                mstore(add(add(B, cl), 192),    0)
                mstore(add(add(B, cl), 224),    q)
            }

            // ── Pack LE uint32 → B+256 ─────────────────────────
            {
                let cd := a.offset
                let nn := mload(0x00)
                for { let i := 0 } lt(i, nn) { i := add(i, 1) } {
                    let v := and(calldataload(add(cd, mul(i, 32))), 0xffffffff)
                    let d := add(add(B, 256), mul(i, 4))
                    mstore8(d,           and(v, 0xff))
                    mstore8(add(d, 1),   and(shr(8,  v), 0xff))
                    mstore8(add(d, 2),   and(shr(16, v), 0xff))
                    mstore8(add(d, 3),   and(shr(24, v), 0xff))
                }
            }

            // ── Ping-pong ──────────────────────────────────────
            {
                let cl  := add(256, mul(mload(0x00), 4))
                let pl  := mul(mload(0x00), 4)
                let src := B
                let dst := add(B, cl)
                let g0  := gas()
                for { let c := 0 } lt(c, 8) { c := add(c, 1) } {
                    if iszero(call(gas(), _stub, 0, src, cl, 0, 0)) {
                        revert(0, 0)
                    }
                    returndatacopy(add(dst, 256), 0, pl)
                    let t := src
                    src := dst
                    dst := t
                }
                gasUsed := sub(g0, gas())
                mstore(0x20, src)
            }

            // ── Unpack LE → uint256[] ──────────────────────────
            {
                let nn := mload(0x00)
                out := mload(0x40)
                mstore(out, nn)
                mstore(0x40, add(add(out, 32), mul(nn, 32)))
                let rd := add(mload(0x20), 256)
                for { let i := 0 } lt(i, nn) { i := add(i, 1) } {
                    let word := mload(add(rd, mul(i, 4)))
                    let v := or(
                        or(and(shr(248, word), 0xff),
                           shl(8,  and(shr(240, word), 0xff))),
                        or(shl(16, and(shr(232, word), 0xff)),
                           shl(24, and(shr(224, word), 0xff))))
                    mstore(add(add(out, 32), mul(i, 32)), v)
                }
            }
        }
    }

    function gasChain8() external returns (uint256) {
        uint256[] memory a = new uint256[](1024);
        for (uint256 i = 0; i < 1024; i++) a[i] = (i * 37 + 5) % q;
        (uint256 g, ) = this.chain8(a);
        return g;
    }
}
