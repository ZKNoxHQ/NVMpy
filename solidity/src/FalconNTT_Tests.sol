// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./FalconNTT_Opcode.sol";

/// @title FalconNTT_Tests — tests and gas measurement for FalconNTT_Opcode
/// Deployed separately so the core contract stays small.

contract FalconNTT_Tests is FalconNTT_Opcode {

    function gasNttForward() external returns (uint256 gasUsed) {
        uint32[512] memory z = _loadZetas();
        uint32[512] memory poly;
        for (uint256 i = 0; i < N; i++) poly[i] = uint32((i * 37 + 5) % Q);
        uint256 g0 = gasleft();
        nttForward(poly, z);
        gasUsed = g0 - gasleft();
    }

    function gasNttInverse() external returns (uint256 gasUsed) {
        uint32[512] memory z = _loadZetas();
        uint32[512] memory poly;
        for (uint256 i = 0; i < N; i++) poly[i] = uint32((i * 37 + 5) % Q);
        uint32[512] memory nttPoly = nttForward(poly, z);
        uint256 g0 = gasleft();
        nttInverse(nttPoly, z);
        gasUsed = g0 - gasleft();
    }

    function testRoundtrip() external returns (bool) {
        uint32[512] memory z = _loadZetas();
        uint32[512] memory poly;
        for (uint256 i = 0; i < N; i++) poly[i] = uint32(i % Q);
        uint32[512] memory recovered = nttInverse(nttForward(poly, z), z);
        for (uint256 i = 0; i < N; i++)
            require(recovered[i] == uint32(i % Q), "roundtrip mismatch");
        return true;
    }

    function testLinearity() external returns (bool) {
        uint32[512] memory z = _loadZetas();
        uint32[512] memory a; uint32[512] memory b;
        for (uint256 i = 0; i < N; i++) {
            a[i] = uint32((i * 37 + 5)  % Q);
            b[i] = uint32((i * 73 + 11) % Q);
        }
        uint32[512] memory ntt_apb = nttForward(pointwiseAdd(a, b), z);
        uint32[512] memory sum_ntt = pointwiseAdd(nttForward(a, z), nttForward(b, z));
        for (uint256 i = 0; i < N; i++)
            require(ntt_apb[i] == sum_ntt[i], "linearity mismatch");
        return true;
    }

    function testRange() external returns (bool) {
        uint32[512] memory z = _loadZetas();
        uint32[512] memory poly;
        for (uint256 i = 0; i < N; i++) poly[i] = uint32((i * 123 + 7) % Q);
        uint32[512] memory nttPoly = nttForward(poly, z);
        for (uint256 i = 0; i < N; i++) require(nttPoly[i] < Q, "NTT out of range");
        uint32[512] memory recovered = nttInverse(nttPoly, z);
        for (uint256 i = 0; i < N; i++) require(recovered[i] < Q, "iNTT out of range");
        return true;
    }

    function testZero() external returns (bool) {
        uint32[512] memory z = _loadZetas();
        uint32[512] memory zero;
        uint32[512] memory nttZero = nttForward(zero, z);
        for (uint256 i = 0; i < N; i++) require(nttZero[i] == 0, "NTT(0) != 0");
        uint32[512] memory inv = nttInverse(nttZero, z);
        for (uint256 i = 0; i < N; i++) require(inv[i] == 0, "iNTT(0) != 0");
        return true;
    }

    function testPolyMulIdentity() external returns (bool) {
        uint32[512] memory z = _loadZetas();
        uint32[512] memory a; uint32[512] memory identity;
        for (uint256 i = 0; i < N; i++) a[i] = uint32((i * 37 + 5) % Q);
        identity[0] = 1;
        uint32[512] memory c = nttInverse(
            pointwiseMul(nttForward(a, z), nttForward(identity, z)), z);
        for (uint256 i = 0; i < N; i++)
            require(c[i] == a[i], "polyMul identity mismatch");
        return true;
    }

    function testConvolution() external returns (bool) {
        uint32[512] memory z = _loadZetas();
        uint32[512] memory a; uint32[512] memory b;
        a[0] = 1; a[1] = 2; a[2] = 3;
        b[0] = 4; b[1] = 5;
        uint32[512] memory c = nttInverse(
            pointwiseMul(nttForward(a, z), nttForward(b, z)), z);
        require(c[0] == 4,  "conv[0]");
        require(c[1] == 13, "conv[1]");
        require(c[2] == 22, "conv[2]");
        require(c[3] == 15, "conv[3]");
        for (uint256 i = 4; i < N; i++) require(c[i] == 0, "conv tail != 0");
        return true;
    }

    function runAllTests() external returns (string memory) {
        this.testRoundtrip();
        this.testLinearity();
        this.testRange();
        this.testZero();
        this.testPolyMulIdentity();
        this.testConvolution();
        return "ALL FALCON TESTS PASSED";
    }
}
