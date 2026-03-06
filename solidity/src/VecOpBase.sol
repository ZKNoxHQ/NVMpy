// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title VecOpBase — shared stub deployment + pack/unpack helpers
///
/// Stub (39-byte runtime):
///   Calldata = [256 bytes args][inLen bytes packed data]
///   1. CALLDATACOPY data → stub memory[0..inLen-1]
///   2. VECOP(inOffset=0, outOffset=0) on stub's own memory
///   3. RETURN memory[0..inLen-1]
///
/// _pack/_unpack: element-by-element for dynamic arrays (handles N=1,2,4,8…),
///               8-at-a-time for fixed uint32[512] (gas-efficient).

abstract contract VecOpBase {

    // initcode (12 bytes) + runtime (39 bytes) = 51 bytes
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

    // ── Pack: uint32[] → N×4 little-endian bytes ─────────────────────────────
    // Element-by-element: works for any N (1, 2, 4, 8, …).
    // Solidity stores uint32 as 32-byte right-aligned slot; we extract the low
    // 4 bytes and write them as LE into buf.
    function _pack(uint32[] memory lanes, bytes memory buf) internal pure {
        assembly {
            let n   := mload(lanes)
            let src := add(lanes, 32)   // pointer to first 32-byte slot
            let dst := add(buf,   32)   // pointer to first output byte
            for { let i := 0 } lt(i, n) { i := add(i, 1) } {
                // lanes[i] value (uint32 sits in low 32 bits of 256-bit slot)
                let v := and(mload(add(src, shl(5, i))), 0xffffffff)
                let d := shl(2, i)      // byte offset = i * 4
                mstore8(add(dst, d),           and(v,        0xff))
                mstore8(add(dst, add(d, 1)),   and(shr(8,  v), 0xff))
                mstore8(add(dst, add(d, 2)),   and(shr(16, v), 0xff))
                mstore8(add(dst, add(d, 3)),   and(shr(24, v), 0xff))
            }
        }
    }

    // Overload for fixed-size uint32[512] — 8-at-a-time via mstore (gas-efficient).
    function _pack512(uint32[512] memory lanes, bytes memory buf) internal pure {
        assembly {
            let src := lanes
            let dst := add(buf, 32)
            for { let i := 0 } lt(i, 64) { i := add(i, 1) } {
                let b := mul(mul(i, 8), 32)
                function bswap32(v) -> r {
                    r := or(or(shl(24, and(v, 0xff)), shl(8, and(v, 0xff00))),
                            or(shr(8, and(v, 0xff0000)), shr(24, and(v, 0xff000000))))
                }
                mstore(dst,
                    or(shl(224, bswap32(mload(add(src, b)))),
                    or(shl(192, bswap32(mload(add(src, add(b,  32))))),
                    or(shl(160, bswap32(mload(add(src, add(b,  64))))),
                    or(shl(128, bswap32(mload(add(src, add(b,  96))))),
                    or(shl(96,  bswap32(mload(add(src, add(b, 128))))),
                    or(shl(64,  bswap32(mload(add(src, add(b, 160))))),
                    or(shl(32,  bswap32(mload(add(src, add(b, 192))))),
                                bswap32(mload(add(src, add(b, 224))))))))))))
                dst := add(dst, 32)
            }
        }
    }

    // ── Unpack: N×4 little-endian bytes → uint32[] ───────────────────────────
    // Element-by-element: works for any N.
    function _unpack(bytes memory buf, uint32[] memory out) internal pure {
        assembly {
            let n   := mload(out)
            let src := add(buf, 32)
            let dst := add(out, 32)
            for { let i := 0 } lt(i, n) { i := add(i, 1) } {
                // Read 4 LE bytes from src + i*4.
                // mload reads 32 bytes big-endian: first byte is at bits [255:248].
                let d    := shl(2, i)
                let word := mload(add(src, d))
                let v := or(
                    or(and(shr(248, word), 0xff),
                       shl(8,  and(shr(240, word), 0xff))),
                    or(shl(16, and(shr(232, word), 0xff)),
                       shl(24, and(shr(224, word), 0xff))))
                mstore(add(dst, shl(5, i)), v)
            }
        }
    }

    function _unpack512(bytes memory buf, uint32[512] memory out) internal pure {
        assembly {
            let src    := add(buf, 32)
            let outptr := out
            for { let i := 0 } lt(i, 64) { i := add(i, 1) } {
                let w := mload(src)
                let b := mul(mul(i, 8), 32)
                function bswap32(v) -> r {
                    r := or(or(shl(24, and(v, 0xff)), shl(8, and(v, 0xff00))),
                            or(shr(8, and(v, 0xff0000)), shr(24, and(v, 0xff000000))))
                }
                mstore(add(outptr, b),           bswap32(and(shr(224, w), 0xffffffff)))
                mstore(add(outptr, add(b, 32)),  bswap32(and(shr(192, w), 0xffffffff)))
                mstore(add(outptr, add(b, 64)),  bswap32(and(shr(160, w), 0xffffffff)))
                mstore(add(outptr, add(b, 96)),  bswap32(and(shr(128, w), 0xffffffff)))
                mstore(add(outptr, add(b,128)),  bswap32(and(shr(96,  w), 0xffffffff)))
                mstore(add(outptr, add(b,160)),  bswap32(and(shr(64,  w), 0xffffffff)))
                mstore(add(outptr, add(b,192)),  bswap32(and(shr(32,  w), 0xffffffff)))
                mstore(add(outptr, add(b,224)),  bswap32(and(          w, 0xffffffff)))
                src := add(src, 32)
            }
        }
    }

    // ── VECOP dispatch ────────────────────────────────────────────────────────
    // Calldata = [256-byte arg block][inLen bytes of packed data]
    // Regular call() so stub has its own memory. Result via returndatacopy.
    function _vecop(
        bytes memory buf,
        uint256 inLen,
        uint256 op,
        uint256 modulus,
        uint256 inBit,
        uint256 outBit,
        uint256 outSide
    ) internal {
        address _stub = stub;
        assembly {
            let dataPtr := add(buf, 32)
            let fp      := mload(0x40)

            mstore(fp,          0)
            mstore(add(fp, 32), inLen)
            mstore(add(fp, 64), 0)
            mstore(add(fp, 96), inBit)
            mstore(add(fp,128), outBit)
            mstore(add(fp,160), outSide)
            mstore(add(fp,192), op)
            mstore(add(fp,224), modulus)

            // Copy packed data after args (word-aligned)
            let dst  := add(fp, 256)
            let src  := dataPtr
            let endW := and(add(add(src, inLen), 31), not(31))
            for {} lt(src, endW) { src := add(src, 32) dst := add(dst, 32) } {
                mstore(dst, mload(src))
            }

            if iszero(call(gas(), _stub, 0, fp, add(256, inLen), 0, 0)) { revert(0, 0) }
            returndatacopy(dataPtr, 0, inLen)
        }
    }
}
