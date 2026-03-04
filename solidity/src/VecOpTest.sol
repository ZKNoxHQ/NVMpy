// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title VecOpTest — on-chain test harness for the VECOP precompile (0x20)
/// @notice Reproduces every test vector from contracts_vecop_test.go
contract VecOpTest {

    address constant VECOP = address(0x20);

    // ---------------------------------------------------------------
    //  ABI builder
    // ---------------------------------------------------------------

    /// @dev Pack header (5 x 32 bytes) + lanes (4 bytes each, big-endian)
    function _buildInput(
        bytes32 opFlag,
        uint256 modulus,
        uint256 inBit,
        uint256 outBit,
        uint256 outSide,
        uint32[] memory lanes
    ) public pure returns (bytes memory) {
        bytes memory buf = new bytes(160 + lanes.length * 4);

        assembly {
            let ptr := add(buf, 32)          // skip length prefix
            mstore(ptr,         opFlag)      // slot 0: op
            mstore(add(ptr, 32), modulus)    // slot 1: modulus
            mstore(add(ptr, 64), inBit)      // slot 2: inIndexBit
            mstore(add(ptr, 96), outBit)     // slot 3: outIndexBit
            mstore(add(ptr,128), outSide)    // slot 4: outSide
        }

        for (uint256 i = 0; i < lanes.length; i++) {
            uint32 v = lanes[i];
            uint256 off = 160 + i * 4;
            buf[off    ] = bytes1(uint8(v >> 24));
            buf[off + 1] = bytes1(uint8(v >> 16));
            buf[off + 2] = bytes1(uint8(v >>  8));
            buf[off + 3] = bytes1(uint8(v));
        }
        return buf;
    }

    /// @dev Decode returned bytes into uint32 array (big-endian)
    function _decodeOutput(bytes memory data) internal pure returns (uint32[] memory) {
        uint256 n = data.length / 4;
        uint32[] memory out = new uint32[](n);
        for (uint256 i = 0; i < n; i++) {
            uint256 off = i * 4;
            out[i] = uint32(uint8(data[off])) << 24
                   | uint32(uint8(data[off + 1])) << 16
                   | uint32(uint8(data[off + 2])) << 8
                   | uint32(uint8(data[off + 3]));
        }
        return out;
    }

    /// @dev Call the precompile, revert on failure
    function _call(bytes memory input) internal view returns (uint32[] memory) {
        (bool ok, bytes memory ret) = VECOP.staticcall(input);
        require(ok, "VECOP staticcall failed");
        return _decodeOutput(ret);
    }

    // ---------------------------------------------------------------
    //  Op flags (right-aligned in bytes32, matching Go layout)
    // ---------------------------------------------------------------

    function _opAdd() internal pure returns (bytes32) {
        return bytes32(uint256(uint8(0x2B)));   // '+'
    }
    function _opSub() internal pure returns (bytes32) {
        return bytes32(uint256(uint8(0x2D)));   // '-'
    }
    function _opMul() internal pure returns (bytes32) {
        return bytes32(uint256(uint8(0x2A)));   // '*'
    }
    function _opDot() internal pure returns (bytes32) {
        // "dot-product" right-aligned in bytes32 (21 zero bytes + 11 ASCII)
        bytes11 dp = "dot-product";
        return bytes32(uint256(uint88(dp)));
    }

    // ---------------------------------------------------------------
    //  Assert helper (pure, just reverts on mismatch)
    // ---------------------------------------------------------------

    function _assertEq(string memory name, uint32 got, uint32 want) internal pure {
        if (got != want) {
            revert(string(abi.encodePacked(
                name, ": got=", _uint2str(got), " want=", _uint2str(want)
            )));
        }
    }

    // ---------------------------------------------------------------
    //  Test 1: BasicAdd — N=4, no modulus
    //  A=[1,2,3,4] B=[10,20,30,40] -> C=[11,22,33,44]
    // ---------------------------------------------------------------

    function testBasicAdd() external view returns (bool) {
        uint32[] memory lanes = new uint32[](8);
        lanes[0] = 1;  lanes[1] = 2;  lanes[2] = 3;  lanes[3] = 4;
        lanes[4] = 10; lanes[5] = 20; lanes[6] = 30; lanes[7] = 40;

        bytes memory input = _buildInput(_opAdd(), 0, 2, 2, 0, lanes);
        uint32[] memory r = _call(input);

        uint32[8] memory expected = [uint32(11), 22, 33, 44, 10, 20, 30, 40];
        for (uint256 i = 0; i < 8; i++) {
            _assertEq("BasicAdd", r[i], expected[i]);
        }
        return true;
    }

    // ---------------------------------------------------------------
    //  Test 2: MulMod — N=2, mod=998244353
    //  500000000*3 mod 998244353 = 501755647
    //  700000000*4 mod 998244353 = 803511294
    // ---------------------------------------------------------------

    function testMulMod() external view returns (bool) {
        uint32[] memory lanes = new uint32[](4);
        lanes[0] = 500000000; lanes[1] = 700000000;
        lanes[2] = 3;         lanes[3] = 4;

        bytes memory input = _buildInput(_opMul(), 998244353, 1, 1, 0, lanes);
        uint32[] memory r = _call(input);

        _assertEq("MulMod[0]", r[0], 501755647);
        _assertEq("MulMod[1]", r[1], 803511294);
        return true;
    }

    // ---------------------------------------------------------------
    //  Test 3: SubMod — N=2, mod=100
    //  10-20 mod 100 = 90,  50-30 mod 100 = 20
    // ---------------------------------------------------------------

    function testSubMod() external view returns (bool) {
        uint32[] memory lanes = new uint32[](4);
        lanes[0] = 10; lanes[1] = 50;
        lanes[2] = 20; lanes[3] = 30;

        bytes memory input = _buildInput(_opSub(), 100, 1, 1, 0, lanes);
        uint32[] memory r = _call(input);

        _assertEq("SubMod[0]", r[0], 90);
        _assertEq("SubMod[1]", r[1], 20);
        return true;
    }

    // ---------------------------------------------------------------
    //  Test 4: Dot product — N=4, no modulus
    //  dot = 1*5+2*6+3*7+4*8 = 70
    // ---------------------------------------------------------------

    function testDot() external view returns (bool) {
        uint32[] memory lanes = new uint32[](8);
        lanes[0] = 1; lanes[1] = 2; lanes[2] = 3; lanes[3] = 4;
        lanes[4] = 5; lanes[5] = 6; lanes[6] = 7; lanes[7] = 8;

        bytes memory input = _buildInput(_opDot(), 0, 2, 2, 0, lanes);
        uint32[] memory r = _call(input);

        _assertEq("Dot", r[0], 70);
        return true;
    }

    // ---------------------------------------------------------------
    //  Test 5: SubNoMod — N=1, wrapping uint32
    //  10 - 20 = 0xFFFFFFF6
    // ---------------------------------------------------------------

    function testSubNoMod() external view returns (bool) {
        uint32[] memory lanes = new uint32[](2);
        lanes[0] = 10; lanes[1] = 20;

        bytes memory input = _buildInput(_opSub(), 0, 0, 0, 0, lanes);
        uint32[] memory r = _call(input);

        _assertEq("SubNoMod", r[0], uint32(0xFFFFFFF6));
        return true;
    }

    // ---------------------------------------------------------------
    //  Test 6: LargeN — N=256, MulMod, mod=998244353
    //  A[i] = i*1000, B[i] = i*777+1
    // ---------------------------------------------------------------

    function testLargeN() external view returns (bool) {
        uint256 N = 256;
        uint256 mod = 998244353;
        uint32[] memory lanes = new uint32[](2 * N);

        for (uint256 i = 0; i < N; i++) {
            lanes[i]     = uint32(i * 1000);
            lanes[N + i] = uint32(i * 777 + 1);
        }

        bytes memory input = _buildInput(_opMul(), mod, 8, 8, 0, lanes);
        uint32[] memory r = _call(input);

        uint256[4] memory checks = [uint256(0), 1, 127, 255];
        for (uint256 c = 0; c < 4; c++) {
            uint256 j = checks[c];
            uint32 want = uint32(
                (uint64(lanes[j]) * uint64(lanes[N + j])) % uint64(mod)
            );
            _assertEq("LargeN", r[j], want);
        }
        return true;
    }

    // ---------------------------------------------------------------
    //  Run all tests
    // ---------------------------------------------------------------

    function runAll() external view returns (string memory) {
        this.testBasicAdd();
        this.testMulMod();
        this.testSubMod();
        this.testDot();
        this.testSubNoMod();
        this.testLargeN();
        return "ALL PASSED";
    }

    // ---------------------------------------------------------------
    //  uint -> string helper
    // ---------------------------------------------------------------

    function _uint2str(uint256 v) internal pure returns (string memory) {
        if (v == 0) return "0";
        uint256 tmp = v;
        uint256 digits;
        while (tmp != 0) { digits++; tmp /= 10; }
        bytes memory b = new bytes(digits);
        while (v != 0) {
            digits--;
            b[digits] = bytes1(uint8(48 + v % 10));
            v /= 10;
        }
        return string(b);
    }
}
