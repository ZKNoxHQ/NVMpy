// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title Chain8_Opcode — 8 chained VECOP opcode (0x4c) via stub, double-buffer
/// @notice Two calldata buffers with identical arg blocks. returndatacopy lands
///         directly into the other buffer's data zone → zero copy.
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
        uint256 n2 = a.length;
        require(n2 >= 2 && n2 % 2 == 0, "bad len");
        uint256 N = n2 / 2;

        uint256 bit;
        { uint256 tmp = N; while (tmp > 1) { tmp >>= 1; bit++; } }

        address _stub = stub;

        assembly ("memory-safe") {
            let packedLen := mul(n2, 4)
            let cdLen     := add(256, packedLen)   // args + data

            // ── Two identical calldata buffers ──────────────────────
            let cd0 := mload(0x40)
            let cd1 := add(cd0, cdLen)
            mstore(0x40, add(cd1, cdLen))

            // Args block cd0
            mstore(cd0,              0)            // unused
            mstore(add(cd0, 32),     packedLen)    // inLen
            mstore(add(cd0, 64),     0)            // unused
            mstore(add(cd0, 96),     bit)          // inBit
            mstore(add(cd0, 128),    bit)          // outBit
            mstore(add(cd0, 160),    0)            // outSide
            mstore(add(cd0, 192),    0)            // op = ADD
            mstore(add(cd0, 224),    q)            // modulus
            // Args block cd1 (identical)
            mstore(cd1,              0)
            mstore(add(cd1, 32),     packedLen)
            mstore(add(cd1, 64),     0)
            mstore(add(cd1, 96),     bit)
            mstore(add(cd1, 128),    bit)
            mstore(add(cd1, 160),    0)
            mstore(add(cd1, 192),    0)
            mstore(add(cd1, 224),    q)

            // ── Pack calldata → cd0 data zone (LE uint32) ──────────
            let data0  := add(cd0, 256)
            let cdBase := a.offset
            for { let i := 0 } lt(i, n2) { i := add(i, 1) } {
                let v := and(calldataload(add(cdBase, mul(i, 32))), 0xffffffff)
                let d := mul(i, 4)
                mstore8(add(data0, d),           and(v, 0xff))
                mstore8(add(data0, add(d, 1)),   and(shr(8,  v), 0xff))
                mstore8(add(data0, add(d, 2)),   and(shr(16, v), 0xff))
                mstore8(add(data0, add(d, 3)),   and(shr(24, v), 0xff))
            }

            // ── Ping-pong: 8 calls, zero copy ──────────────────────
            let src := cd0
            let dst := cd1

            let g0 := gas()

            for { let c := 0 } lt(c, 8) { c := add(c, 1) } {
                if iszero(call(gas(), _stub, 0, src, cdLen, 0, 0)) {
                    revert(0, 0)
                }
                // Return data → dst's data zone directly
                returndatacopy(add(dst, 256), 0, packedLen)
                // Swap
                let tmp := src
                src := dst
                dst := tmp
            }

            gasUsed := sub(g0, gas())

            // ── Unpack from src's data zone (LE → uint256[]) ────────
            let rd := add(src, 256)
            out := mload(0x40)
            mstore(out, n2)
            let oD := add(out, 32)
            mstore(0x40, add(oD, mul(n2, 32)))

            for { let i := 0 } lt(i, n2) { i := add(i, 1) } {
                let d := mul(i, 4)
                let word := mload(add(rd, d))
                let v := or(
                    or(and(shr(248, word), 0xff),
                       shl(8,  and(shr(240, word), 0xff))),
                    or(shl(16, and(shr(232, word), 0xff)),
                       shl(24, and(shr(224, word), 0xff))))
                mstore(add(oD, mul(i, 32)), v)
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
