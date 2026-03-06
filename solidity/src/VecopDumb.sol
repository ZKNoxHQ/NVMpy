// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

/// @title VecopDumb — 27 chained VECOP calls, no NTT logic
/// @notice Measures raw VECOP overhead: pack once, chain 27 calls, unpack once
contract VecopDumb {

    uint256 constant n = 512;
    uint256 constant q = 12289;

    /// @notice Chain 27 VECOP ADD calls on same data
    function chain27(uint256[] memory a) external view returns (uint256 gasUsed) {
        assembly ("memory-safe") {
            // Allocate: vecBuf (2208) + outBuf (2048)
            let vecBuf := mload(0x40)
            let outBuf := add(vecBuf, 2208)
            mstore(0x40, add(outBuf, 2048))

            let vecData := add(vecBuf, 160)

            // Header: ADD, q, inBit=8, outBit=8, outSide=0
            mstore(vecBuf, 0x2b)              // '+'
            mstore(add(vecBuf, 32), q)
            mstore(add(vecBuf, 64), 8)        // inBit
            mstore(add(vecBuf, 96), 8)        // outBit
            mstore(add(vecBuf, 128), 0)       // outSide

            // Pack uint256[] → packed uint32 into vecData
            let src := add(a, 32)
            for { let i := 0 } lt(i, 64) { i := add(i, 1) } {
                let b := mul(i, 256)
                let w := shl(224, and(mload(add(src, b)), 0xffffffff))
                w := or(w, shl(192, and(mload(add(src, add(b, 32))), 0xffffffff)))
                w := or(w, shl(160, and(mload(add(src, add(b, 64))), 0xffffffff)))
                w := or(w, shl(128, and(mload(add(src, add(b, 96))), 0xffffffff)))
                w := or(w, shl(96,  and(mload(add(src, add(b, 128))), 0xffffffff)))
                w := or(w, shl(64,  and(mload(add(src, add(b, 160))), 0xffffffff)))
                w := or(w, shl(32,  and(mload(add(src, add(b, 192))), 0xffffffff)))
                w := or(w,          and(mload(add(src, add(b, 224))), 0xffffffff))
                mstore(add(vecData, shl(5, i)), w)
            }

            // Measure: 27 chained VECOP calls
            let g0 := gas()

            for { let c := 0 } lt(c, 27) { c := add(c, 1) } {
                // Call VECOP: vecBuf → outBuf
                if iszero(staticcall(gas(), 0x20, vecBuf, 2208, outBuf, 2048)) {
                    revert(0, 0)
                }
                // Copy outBuf → vecData (output becomes next input)
                for { let w := 0 } lt(w, 64) { w := add(w, 1) } {
                    let off := shl(5, w)
                    mstore(add(vecData, off), mload(add(outBuf, off)))
                }
            }

            gasUsed := sub(g0, gas())
        }
    }

    /// @notice Same but with direct write: VECOP output goes straight into vecData
    ///         No copy between calls
    function chain27_nocopy(uint256[] memory a) external view returns (uint256 gasUsed) {
        assembly ("memory-safe") {
            let vecBuf := mload(0x40)
            mstore(0x40, add(vecBuf, 2208))

            let vecData := add(vecBuf, 160)

            mstore(vecBuf, 0x2b)
            mstore(add(vecBuf, 32), q)
            mstore(add(vecBuf, 64), 8)
            mstore(add(vecBuf, 96), 8)
            mstore(add(vecBuf, 128), 0)

            // Pack
            let src := add(a, 32)
            for { let i := 0 } lt(i, 64) { i := add(i, 1) } {
                let b := mul(i, 256)
                let w := shl(224, and(mload(add(src, b)), 0xffffffff))
                w := or(w, shl(192, and(mload(add(src, add(b, 32))), 0xffffffff)))
                w := or(w, shl(160, and(mload(add(src, add(b, 64))), 0xffffffff)))
                w := or(w, shl(128, and(mload(add(src, add(b, 96))), 0xffffffff)))
                w := or(w, shl(96,  and(mload(add(src, add(b, 128))), 0xffffffff)))
                w := or(w, shl(64,  and(mload(add(src, add(b, 160))), 0xffffffff)))
                w := or(w, shl(32,  and(mload(add(src, add(b, 192))), 0xffffffff)))
                w := or(w,          and(mload(add(src, add(b, 224))), 0xffffffff))
                mstore(add(vecData, shl(5, i)), w)
            }

            // Measure: 27 calls, output written directly to vecData
            let g0 := gas()

            for { let c := 0 } lt(c, 27) { c := add(c, 1) } {
                // Write output directly on top of vecData
                if iszero(staticcall(gas(), 0x20, vecBuf, 2208, vecData, 2048)) {
                    revert(0, 0)
                }
            }

            gasUsed := sub(g0, gas())
        }
    }

    function _makeTestPoly() internal pure returns (uint256[] memory a) {
        a = new uint256[](n);
        for (uint256 i = 0; i < n; i++) a[i] = (i * 37 + 5) % q;
    }

    function gasChain27() external view returns (uint256) {
        return this.chain27(_makeTestPoly());
    }

    function gasChain27Nocopy() external view returns (uint256) {
        return this.chain27_nocopy(_makeTestPoly());
    }
}
