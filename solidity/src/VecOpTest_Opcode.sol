// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./VecOpBase.sol";

contract VecOpTest_Opcode is VecOpBase {

    uint256 constant OP_ADD = 0;
    uint256 constant OP_SUB = 1;
    uint256 constant OP_MUL = 2;
    uint256 constant OP_DOT = 3;

    function _log2(uint256 n) internal pure returns (uint256 r) {
        while (n > 1) { n >>= 1; r++; }
    }

    function _assertEq(string memory name, uint32 got, uint32 want) internal pure {
        if (got != want) revert(string(abi.encodePacked(
            name, ": got=", _uint2str(got), " want=", _uint2str(want))));
    }

    function _buildLanes(uint256 N) internal pure returns (uint32[] memory lanes) {
        lanes = new uint32[](2 * N);
        for (uint256 i = 0; i < N; i++) {
            lanes[i]     = uint32((i * 1000 + 7) % 998244353);
            lanes[N + i] = uint32((i * 777  + 3) % 998244353);
        }
    }

    function _callVecop(
        uint32[] memory lanes,
        uint256 op,
        uint256 modulus,
        uint256 inBit,
        uint256 outBit,
        uint256 outSide
    ) internal returns (uint32[] memory result) {
        uint256 dataLen = lanes.length * 4;
        bytes memory buf = new bytes(dataLen);
        _pack(lanes, buf);
        _vecop(buf, dataLen, op, modulus, inBit, outBit, outSide);
        result = new uint32[](lanes.length);
        _unpack(buf, result);
    }

    function testBasicAdd() external returns (bool) {
        uint32[] memory lanes = new uint32[](8);
        lanes[0] = 1;  lanes[1] = 2;  lanes[2] = 3;  lanes[3] = 4;
        lanes[4] = 10; lanes[5] = 20; lanes[6] = 30; lanes[7] = 40;
        uint32[] memory r = _callVecop(lanes, OP_ADD, 0, 2, 2, 0);
        uint32[8] memory exp = [uint32(11), 22, 33, 44, 10, 20, 30, 40];
        for (uint256 i = 0; i < 8; i++) _assertEq("BasicAdd", r[i], exp[i]);
        return true;
    }

    function testMulMod() external returns (bool) {
        uint32[] memory lanes = new uint32[](4);
        lanes[0] = 500000000; lanes[1] = 700000000;
        lanes[2] = 3;         lanes[3] = 4;
        uint32[] memory r = _callVecop(lanes, OP_MUL, 998244353, 1, 1, 0);
        _assertEq("MulMod[0]", r[0], 501755647);
        _assertEq("MulMod[1]", r[1], 803511294);
        return true;
    }

    function testSubMod() external returns (bool) {
        uint32[] memory lanes = new uint32[](4);
        lanes[0] = 10; lanes[1] = 50;
        lanes[2] = 20; lanes[3] = 30;
        uint32[] memory r = _callVecop(lanes, OP_SUB, 100, 1, 1, 0);
        _assertEq("SubMod[0]", r[0], 90);
        _assertEq("SubMod[1]", r[1], 20);
        return true;
    }

    function testDot() external returns (bool) {
        uint32[] memory lanes = new uint32[](8);
        lanes[0] = 1; lanes[1] = 2; lanes[2] = 3; lanes[3] = 4;
        lanes[4] = 5; lanes[5] = 6; lanes[6] = 7; lanes[7] = 8;
        uint32[] memory r = _callVecop(lanes, OP_DOT, 0, 2, 2, 0);
        _assertEq("Dot", r[0], 70);
        return true;
    }

    function testSubNoMod() external returns (bool) {
        uint32[] memory lanes = new uint32[](2);
        lanes[0] = 10; lanes[1] = 20;
        uint32[] memory r = _callVecop(lanes, OP_SUB, 0, 0, 0, 0);
        _assertEq("SubNoMod", r[0], uint32(0xFFFFFFF6));
        return true;
    }

    function runAll() external returns (string memory) {
        this.testBasicAdd();
        this.testMulMod();
        this.testSubMod();
        this.testDot();
        this.testSubNoMod();
        return "ALL PASSED";
    }

    function validate(uint256 op, uint256 modulus, uint256 N) external returns (bool) {
        uint32[] memory lanes = _buildLanes(N);
        uint256 inBit = _log2(N);
        uint32[] memory r = _callVecop(lanes, op, modulus, inBit, inBit, 0);
        uint256[4] memory checks = [uint256(0), N / 4, N / 2, N - 1];
        for (uint256 c = 0; c < 4; c++) {
            uint256 j = checks[c];
            uint32 a = lanes[j]; uint32 b = lanes[N + j]; uint32 expected;
            if (op == OP_ADD) {
                uint64 res = uint64(a) + uint64(b);
                expected = modulus > 0 ? uint32(res % uint64(modulus)) : uint32(res);
            } else if (op == OP_SUB) {
                if (modulus > 0) expected = uint32((uint64(a) + uint64(modulus) - uint64(b)) % uint64(modulus));
                else             expected = a - b;
            } else if (op == OP_MUL) {
                uint64 res = uint64(a) * uint64(b);
                expected = modulus > 0 ? uint32(res % uint64(modulus)) : uint32(res);
            } else {
                uint64 acc = 0;
                for (uint256 k = 0; k < N; k++) { acc += uint64(lanes[k]) * uint64(lanes[N + k]); if (modulus > 0) acc %= uint64(modulus); }
                _assertEq("validate.dot", r[0], uint32(acc)); return true;
            }
            _assertEq("validate", r[j], expected);
        }
        return true;
    }

    function benchSingle(uint256 op, uint256 modulus, uint256 N) external returns (uint256 gasUsed) {
        uint32[] memory lanes = _buildLanes(N);
        uint256 inBit = _log2(N);
        uint256 g0 = gasleft();
        _callVecop(lanes, op, modulus, inBit, inBit, 0);
        gasUsed = g0 - gasleft();
    }

    function _uint2str(uint256 v) internal pure returns (string memory) {
        if (v == 0) return "0";
        uint256 tmp = v; uint256 digits;
        while (tmp != 0) { digits++; tmp /= 10; }
        bytes memory b = new bytes(digits);
        while (v != 0) { digits--; b[digits] = bytes1(uint8(48 + v % 10)); v /= 10; }
        return string(b);
    }
}
