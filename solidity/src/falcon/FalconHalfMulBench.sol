// SPDX-License-Identifier: MIT
// Copyright (C) 2026 - ZKNOX
pragma solidity ^0.8.24;

import "../ethfalcon/ZKNOX_NTT_NVMpy_Fast.sol";

/// @title FalconHalfMulBench — s1 = INTT(NTT(s2) o h) through VECOP
/// @notice Same pipeline as ZKNOX_falcon_NVMpy.halfMul (unpack s2, forward NTT,
///         unpack h, pointwise product, inverse NTT), compact I/O. Compared in
///         rebuild_and_test.sh with the ETHFALCON SWAR reference
///         (solidity/ethfalcon_ref, Falcon8Ref): same inputs, same output.
contract FalconHalfMulBench is ZKNOX_NTT_NVMpy_Fast {
    function halfMul(uint256[] memory s2, uint256[] memory h) external view returns (uint256[] memory s1) {
        require(s2.length == 32 && h.length == 32, "compact length");
        s1 = new uint256[](32);
        uint256 B = _scratch();
        _pipeline(s2, h, B);
        _packU32ToCompact(B + 2144, s1);
    }

    /// @notice gas of the pipeline on the fixed test vectors (compact s2 and h
    ///         in memory -> s1 as u32 lanes, the form its norm check reads)
    function gasHalfMul() external view returns (uint256 g) {
        (uint256[] memory s2, uint256[] memory h) = _testVectors();
        uint256 B = _scratch();
        uint256 g0 = gasleft();
        _pipeline(s2, h, B);
        g = g0 - gasleft();
    }

    function _pipeline(uint256[] memory s2, uint256[] memory h, uint256 B) internal view {
        _unpackCompactToU32(s2, B + 2144);
        _nttFwdPacked(B);
        _unpackCompactToU32(h, B + 4192);
        _vecMulModPacked(B);
        assembly ("memory-safe") {
            mcopy(add(B, 2144), add(B, 8288), 2048)
        }
        _nttInvPacked(B);
    }

    function _scratch() internal pure returns (uint256 B) {
        assembly ("memory-safe") {
            B := mload(0x40)
            mstore(0x40, add(B, 16384))
        }
    }

    /// @dev s2_i = (37 i + 5) mod q, h_i = (73 i + 11) mod q, same as Falcon8Ref
    function _testVectors() internal pure returns (uint256[] memory s2, uint256[] memory h) {
        s2 = new uint256[](32);
        h = new uint256[](32);
        for (uint256 i = 0; i < 512; i++) {
            s2[i >> 4] |= ((37 * i + 5) % Q) << (16 * (i & 15));
            h[i >> 4] |= ((73 * i + 11) % Q) << (16 * (i & 15));
        }
    }
}
