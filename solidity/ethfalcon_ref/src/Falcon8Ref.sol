// SPDX-License-Identifier: MIT
// Copyright (C) 2026 - ZKNOX
pragma solidity ^0.8.25;

import {falconProduct8} from "./ZKNOX_NTT_falcon8.sol";

/// @title Falcon8Ref — ETHFALCON SWAR reference for s1 = INTT(NTT(s2) o h)
/// @notice Wraps falconProduct8 (ETHFALCON exp/pq-verifier-gas 012e080, eight
///         32-bit lanes per word, Montgomery R = 2^16) with the I/O of the NVMpy
///         FalconHalfMulBench.halfMul: compact s2 and key h (16 coefficients of
///         16 bits per word, coefficient 16w + j at bits 16j), canonical compact
///         s1. Both take the key in the same NTT order: equal outputs on equal
///         inputs (checked by scripts/rebuild_and_test.sh, step 7).
contract Falcon8Ref {
    uint256 internal constant Q = 12289;

    function halfMul(uint256[] memory s2, uint256[] memory h) external pure returns (uint256[] memory s1) {
        uint256[] memory A = falconProduct8(s2, h);
        s1 = new uint256[](32);
        // lane i (word i / 8, bits 32 (i % 8)) holds 3q + 6144 - x, x < 3q, x = s1_i mod q
        for (uint256 w = 0; w < 32; w++) {
            uint256 out;
            for (uint256 j = 0; j < 16; j++) {
                uint256 i = 16 * w + j;
                uint256 lane = (A[i >> 3] >> (32 * (i & 7))) & 0xffffffff;
                out |= ((3 * Q + 6144 - lane) % Q) << (16 * j);
            }
            s1[w] = out;
        }
    }

    /// @notice gas of falconProduct8 alone on the fixed test vectors (compact
    ///         s2 and h in memory -> s1 on eight lanes, the form its norm check reads)
    function gasHalfMul() external view returns (uint256 g) {
        (uint256[] memory s2, uint256[] memory h) = _testVectors();
        uint256 g0 = gasleft();
        uint256[] memory A = falconProduct8(s2, h);
        g = g0 - gasleft();
        assembly ("memory-safe") {
            pop(mload(A))
        }
    }

    /// @dev s2_i = (37 i + 5) mod q, h_i = (73 i + 11) mod q, same as FalconHalfMulBench
    function _testVectors() internal pure returns (uint256[] memory s2, uint256[] memory h) {
        s2 = new uint256[](32);
        h = new uint256[](32);
        for (uint256 i = 0; i < 512; i++) {
            s2[i >> 4] |= ((37 * i + 5) % Q) << (16 * (i & 15));
            h[i >> 4] |= ((73 * i + 11) % Q) << (16 * (i & 15));
        }
    }
}
