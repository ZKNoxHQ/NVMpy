// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {NTTFwd_Reshape} from "./NTTFwd_Reshape.sol";
import {NTTInv_Reshape} from "./NTTInv_Reshape.sol";

/// @title NTT_Reshape_Tests — Algebraic property tests for reshape NTT
contract NTT_Reshape_Tests {

    uint256 constant Q = 12289;
    uint256 constant N = 512;

    NTTFwd_Reshape public fwd;
    NTTInv_Reshape public inv;

    constructor() {
        fwd = new NTTFwd_Reshape();
        inv = new NTTInv_Reshape();
    }

    // ═══════════════════════════════════════════════════════════════
    //  Helpers
    // ═══════════════════════════════════════════════════════════════

    function _testPoly() internal pure returns (uint256[] memory a) {
        a = new uint256[](N);
        for (uint256 i = 0; i < N; i++) a[i] = (i * 37 + 5) % Q;
    }

    function _testPoly2() internal pure returns (uint256[] memory a) {
        a = new uint256[](N);
        for (uint256 i = 0; i < N; i++) a[i] = (i * 73 + 11) % Q;
    }

    function _zeroPoly() internal pure returns (uint256[] memory a) {
        a = new uint256[](N);
    }

    function _polyAdd(uint256[] memory a, uint256[] memory b) internal pure returns (uint256[] memory c) {
        c = new uint256[](N);
        for (uint256 i = 0; i < N; i++) c[i] = (a[i] + b[i]) % Q;
    }

    function _polyEq(uint256[] memory a, uint256[] memory b) internal pure returns (bool) {
        for (uint256 i = 0; i < N; i++) {
            if (a[i] != b[i]) return false;
        }
        return true;
    }

    function _polyPointwiseMul(uint256[] memory a, uint256[] memory b) internal pure returns (uint256[] memory c) {
        c = new uint256[](N);
        for (uint256 i = 0; i < N; i++) c[i] = mulmod(a[i], b[i], Q);
    }

    // ═══════════════════════════════════════════════════════════════
    //  Tests
    // ═══════════════════════════════════════════════════════════════

    /// @notice iNTT(NTT(a)) == a
    function testRoundtrip() external view returns (bool) {
        uint256[] memory a = _testPoly();
        uint256[] memory result = inv.nttInverse(fwd.nttForward(a));
        require(_polyEq(result, a), "roundtrip failed");
        return true;
    }

    /// @notice NTT(0) == 0
    function testZeroFwd() external view returns (bool) {
        uint256[] memory z = _zeroPoly();
        require(_polyEq(fwd.nttForward(z), z), "NTT(0) != 0");
        return true;
    }

    /// @notice iNTT(0) == 0
    function testZeroInv() external view returns (bool) {
        uint256[] memory z = _zeroPoly();
        require(_polyEq(inv.nttInverse(z), z), "iNTT(0) != 0");
        return true;
    }

    /// @notice NTT(a+b) == NTT(a) + NTT(b)
    function testLinearity() external view returns (bool) {
        uint256[] memory a = _testPoly();
        uint256[] memory b = _testPoly2();
        uint256[] memory lhs = fwd.nttForward(_polyAdd(a, b));
        uint256[] memory rhs = _polyAdd(fwd.nttForward(a), fwd.nttForward(b));
        require(_polyEq(lhs, rhs), "linearity failed");
        return true;
    }

    /// @notice All NTT outputs in [0, Q)
    function testRange() external view returns (bool) {
        uint256[] memory a = _testPoly();
        uint256[] memory ntt_a = fwd.nttForward(a);
        for (uint256 i = 0; i < N; i++) {
            require(ntt_a[i] < Q, "NTT output out of range");
        }
        return true;
    }

    /// @notice iNTT(NTT(a) * NTT([1,0,...,0])) == a (identity mul)
    function testIdentity() external view returns (bool) {
        uint256[] memory a = _testPoly();
        uint256[] memory one = new uint256[](N);
        one[0] = 1;
        uint256[] memory result = inv.nttInverse(
            _polyPointwiseMul(fwd.nttForward(a), fwd.nttForward(one))
        );
        require(_polyEq(result, a), "identity mul failed");
        return true;
    }

    /// @notice Convolution: (1+2x+3x²)(4+5x) = 4+13x+22x²+15x³
    function testConvolution() external view returns (bool) {
        uint256[] memory p = new uint256[](N);
        p[0] = 1; p[1] = 2; p[2] = 3;
        uint256[] memory q_ = new uint256[](N);
        q_[0] = 4; q_[1] = 5;
        uint256[] memory prod = inv.nttInverse(
            _polyPointwiseMul(fwd.nttForward(p), fwd.nttForward(q_))
        );
        require(prod[0] == 4,  "conv coeff0");
        require(prod[1] == 13, "conv coeff1");
        require(prod[2] == 22, "conv coeff2");
        require(prod[3] == 15, "conv coeff3");
        for (uint256 i = 4; i < N; i++) {
            require(prod[i] == 0, "conv rest != 0");
        }
        return true;
    }

    // ═══════════════════════════════════════════════════════════════
    //  Gas benchmarks
    // ═══════════════════════════════════════════════════════════════

    function gasNttForward() external view returns (uint256) {
        return fwd.gasNttForward();
    }

    function gasNttInverse() external view returns (uint256) {
        return inv.gasNttInverse();
    }
}
