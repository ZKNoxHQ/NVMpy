// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

/// @notice Direct VECOP precompile calls with 96-byte header (production format).
contract SingleVecopCall {

    /// @notice ADD: VECOP-N=128, inIndexBit=7.
    ///   Input: 256 lanes [1, 2, ..., 256]
    ///   With inBit=7: A = lanes 0..127 = [1..128], B = lanes 128..255 = [129..256]
    ///   ADD (no mod): C[0] = 130, C[1] = 132
    function callAdd_N128_inBit7() external view returns (uint256 first0, uint256 first1, uint256 retSize) {
        uint256 B;
        assembly { B := mload(0x40) mstore(0x40, add(B, 4096)) }

        // 96-byte header: [op | mod | inBit]
        assembly {
            mstore(add(B, 0), 0x2b)   // ADD
            mstore(add(B, 32), 0)     // mod = 0 (no reduction)
            mstore(add(B, 64), 7)     // inBit = 7
        }
        // Payload starts at B+96. 256 uint32 BE packed in 32 words of 32 bytes each.
        for (uint256 i = 0; i < 32; i++) {
            uint256 base = 1 + i * 8;
            uint256 w =
                (base       << 224) |
                ((base + 1) << 192) |
                ((base + 2) << 160) |
                ((base + 3) << 128) |
                ((base + 4) <<  96) |
                ((base + 5) <<  64) |
                ((base + 6) <<  32) |
                 (base + 7);
            assembly { mstore(add(add(B, 96), mul(i, 32)), w) }
        }

        // input_length = 96 + 8*128 = 1120, output_length = 4*128 = 512
        uint256 outBuf;
        assembly { outBuf := mload(0x40) mstore(0x40, add(outBuf, 512)) }
        bool ok;
        assembly {
            ok := staticcall(gas(), 0x20, B, 1120, outBuf, 512)
            retSize := returndatasize()
        }
        require(ok, "staticcall failed");

        uint256 word;
        assembly { word := mload(outBuf) }
        first0 = (word >> 224) & 0xFFFFFFFF;
        first1 = (word >> 192) & 0xFFFFFFFF;
    }

    /// @notice ADD: VECOP-N=256, inIndexBit=8.
    ///   Input: 512 lanes [1, 2, ..., 512]
    ///   With inBit=8: A = [1..256], B = [257..512]
    ///   ADD: C[0] = 258, C[1] = 260
    function callAdd_N256_inBit8() external view returns (uint256 first0, uint256 first1, uint256 retSize) {
        uint256 B;
        assembly { B := mload(0x40) mstore(0x40, add(B, 4096)) }

        assembly {
            mstore(add(B, 0), 0x2b)
            mstore(add(B, 32), 0)
            mstore(add(B, 64), 8)
        }
        for (uint256 i = 0; i < 64; i++) {
            uint256 base = 1 + i * 8;
            uint256 w =
                (base       << 224) |
                ((base + 1) << 192) |
                ((base + 2) << 160) |
                ((base + 3) << 128) |
                ((base + 4) <<  96) |
                ((base + 5) <<  64) |
                ((base + 6) <<  32) |
                 (base + 7);
            assembly { mstore(add(add(B, 96), mul(i, 32)), w) }
        }

        // input_length = 96 + 8*256 = 2144, output_length = 4*256 = 1024
        uint256 outBuf;
        assembly { outBuf := mload(0x40) mstore(0x40, add(outBuf, 1024)) }
        bool ok;
        assembly {
            ok := staticcall(gas(), 0x20, B, 2144, outBuf, 1024)
            retSize := returndatasize()
        }
        require(ok, "staticcall failed");

        uint256 word;
        assembly { word := mload(outBuf) }
        first0 = (word >> 224) & 0xFFFFFFFF;
        first1 = (word >> 192) & 0xFFFFFFFF;
    }
}
