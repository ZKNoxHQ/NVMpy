// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import "../dilithium/DilithiumNTT_Packed.sol";
import "../dilithium/DilithiumNTT_Yul.sol";

/// @notice Compare VECOP forward output coefficient-by-coefficient against Yul (textbook NTT).
contract CompareVecopYul {
    DilithiumNTT_Packed public immutable vecop;
    DilithiumNTT_Yul    public immutable yul;

    constructor() {
        vecop = new DilithiumNTT_Packed();
        yul   = new DilithiumNTT_Yul();
    }

    /// @notice True iff vecop.nttForward(testPoly) == yul.nttForward(testPoly) coefficient-wise.
    function forwardsMatch() external view returns (bool, uint256, uint256, uint256) {
        uint256 q = 8380417;
        uint256[] memory a = new uint256[](256);
        for (uint256 i = 0; i < 256; i++) a[i] = (i * 37 + 5) % q;

        uint256[] memory vY = yul.nttForward(a);
        uint256[] memory vV = vecop.nttForward(a);

        for (uint256 i = 0; i < 256; i++) {
            if (vY[i] != vV[i]) {
                return (false, i, vY[i], vV[i]);  // first divergent position
            }
        }
        return (true, 0, 0, 0);
    }

    /// @notice Same on delta input
    function forwardsMatchDelta() external view returns (bool, uint256, uint256, uint256) {
        uint256[] memory delta = new uint256[](256);
        delta[0] = 1;
        uint256[] memory vY = yul.nttForward(delta);
        uint256[] memory vV = vecop.nttForward(delta);

        for (uint256 i = 0; i < 256; i++) {
            if (vY[i] != vV[i]) {
                return (false, i, vY[i], vV[i]);
            }
        }
        return (true, 0, 0, 0);
    }

    /// @notice First 4 values of VECOP forward(delta) for inspection
    function vecopForwardDelta() external view returns (uint256, uint256, uint256, uint256) {
        uint256[] memory delta = new uint256[](256);
        delta[0] = 1;
        uint256[] memory v = vecop.nttForward(delta);
        return (v[0], v[1], v[2], v[3]);
    }

    /// @notice First 4 values of Yul forward(delta) — should be [1, 1, 1, 1]
    function yulForwardDelta() external view returns (uint256, uint256, uint256, uint256) {
        uint256[] memory delta = new uint256[](256);
        delta[0] = 1;
        uint256[] memory v = yul.nttForward(delta);
        return (v[0], v[1], v[2], v[3]);
    }
}
