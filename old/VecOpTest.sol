// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title VecOpTest — test + benchmark harness for VECOP precompile (0x20)
contract VecOpTest {

    address constant VECOP = address(0x20);
    uint256 constant BENCH_ITERS = 100;

    // ---------------------------------------------------------------
    //  Op codes (matching Go kernel)
    // ---------------------------------------------------------------
    uint8 constant OP_ADD = 0;
    uint8 constant OP_SUB = 1;
    uint8 constant OP_MUL = 2;
    uint8 constant OP_DOT = 3;

    function _opFlag(uint8 op) internal pure returns (bytes32) {
        if (op == OP_ADD) return bytes32(uint256(0x2B));  // '+'
        if (op == OP_SUB) return bytes32(uint256(0x2D));  // '-'
        if (op == OP_MUL) return bytes32(uint256(0x2A));  // '*'
        // DOT
        bytes11 dp = "dot-product";
        return bytes32(uint256(uint88(dp)));
    }

    // ---------------------------------------------------------------
    //  Helpers
    // ---------------------------------------------------------------

    function _log2(uint256 n) internal pure returns (uint256 r) {
        while (n > 1) { n >>= 1; r++; }
    }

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
            let ptr := add(buf, 32)
            mstore(ptr,         opFlag)
            mstore(add(ptr, 32), modulus)
            mstore(add(ptr, 64), inBit)
            mstore(add(ptr, 96), outBit)
            mstore(add(ptr,128), outSide)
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

    function _call(bytes memory input) internal view returns (uint32[] memory) {
        (bool ok, bytes memory ret) = VECOP.staticcall(input);
        require(ok, "VECOP staticcall failed");
        return _decodeOutput(ret);
    }

    function _assertEq(string memory name, uint32 got, uint32 want) internal pure {
        if (got != want) {
            revert(string(abi.encodePacked(
                name, ": got=", _uint2str(got), " want=", _uint2str(want)
            )));
        }
    }

    function _buildLanes(uint256 N) internal pure returns (uint32[] memory) {
        uint32[] memory lanes = new uint32[](2 * N);
        for (uint256 i = 0; i < N; i++) {
            lanes[i]     = uint32((i * 1000 + 7) % 998244353);
            lanes[N + i] = uint32((i * 777  + 3) % 998244353);
        }
        return lanes;
    }

    // ---------------------------------------------------------------
    //  Specific test vectors (from contracts_vecop_test.go)
    // ---------------------------------------------------------------

    function testBasicAdd() external view returns (bool) {
        uint32[] memory lanes = new uint32[](8);
        lanes[0] = 1;  lanes[1] = 2;  lanes[2] = 3;  lanes[3] = 4;
        lanes[4] = 10; lanes[5] = 20; lanes[6] = 30; lanes[7] = 40;
        bytes memory input = _buildInput(_opFlag(OP_ADD), 0, 2, 2, 0, lanes);
        uint32[] memory r = _call(input);
        uint32[8] memory expected = [uint32(11), 22, 33, 44, 10, 20, 30, 40];
        for (uint256 i = 0; i < 8; i++) {
            _assertEq("BasicAdd", r[i], expected[i]);
        }
        return true;
    }

    function testMulMod() external view returns (bool) {
        uint32[] memory lanes = new uint32[](4);
        lanes[0] = 500000000; lanes[1] = 700000000;
        lanes[2] = 3;         lanes[3] = 4;
        bytes memory input = _buildInput(_opFlag(OP_MUL), 998244353, 1, 1, 0, lanes);
        uint32[] memory r = _call(input);
        _assertEq("MulMod[0]", r[0], 501755647);
        _assertEq("MulMod[1]", r[1], 803511294);
        return true;
    }

    function testSubMod() external view returns (bool) {
        uint32[] memory lanes = new uint32[](4);
        lanes[0] = 10; lanes[1] = 50;
        lanes[2] = 20; lanes[3] = 30;
        bytes memory input = _buildInput(_opFlag(OP_SUB), 100, 1, 1, 0, lanes);
        uint32[] memory r = _call(input);
        _assertEq("SubMod[0]", r[0], 90);
        _assertEq("SubMod[1]", r[1], 20);
        return true;
    }

    function testDot() external view returns (bool) {
        uint32[] memory lanes = new uint32[](8);
        lanes[0] = 1; lanes[1] = 2; lanes[2] = 3; lanes[3] = 4;
        lanes[4] = 5; lanes[5] = 6; lanes[6] = 7; lanes[7] = 8;
        bytes memory input = _buildInput(_opFlag(OP_DOT), 0, 2, 2, 0, lanes);
        uint32[] memory r = _call(input);
        _assertEq("Dot", r[0], 70);
        return true;
    }

    function testSubNoMod() external view returns (bool) {
        uint32[] memory lanes = new uint32[](2);
        lanes[0] = 10; lanes[1] = 20;
        bytes memory input = _buildInput(_opFlag(OP_SUB), 0, 0, 0, 0, lanes);
        uint32[] memory r = _call(input);
        _assertEq("SubNoMod", r[0], uint32(0xFFFFFFF6));
        return true;
    }

    function runAll() external view returns (string memory) {
        this.testBasicAdd();
        this.testMulMod();
        this.testSubMod();
        this.testDot();
        this.testSubNoMod();
        return "ALL PASSED";
    }

    // ---------------------------------------------------------------
    //  Generic validation: any op, any N
    //  Computes expected values in Solidity, compares with precompile
    // ---------------------------------------------------------------

    function validate(uint8 op, uint256 mod, uint256 N) external view returns (bool) {
        uint32[] memory lanes = _buildLanes(N);
        uint256 inBit = _log2(N);
        bytes memory input = _buildInput(_opFlag(op), mod, inBit, inBit, 0, lanes);
        uint32[] memory r = _call(input);

        // Spot-check 4 indices
        uint256[4] memory checks = [uint256(0), N / 4, N / 2, N - 1];

        for (uint256 c = 0; c < 4; c++) {
            uint256 j = checks[c];
            uint32 a = lanes[j];
            uint32 b = lanes[N + j];
            uint32 expected;

            if (op == OP_ADD) {
                uint64 res = uint64(a) + uint64(b);
                expected = mod > 0 ? uint32(res % uint64(mod)) : uint32(res);
            } else if (op == OP_SUB) {
                if (mod > 0) {
                    uint64 res = uint64(a) + uint64(mod) - uint64(b);
                    expected = uint32(res % uint64(mod));
                } else {
                    expected = a - b;
                }
            } else if (op == OP_MUL) {
                uint64 res = uint64(a) * uint64(b);
                expected = mod > 0 ? uint32(res % uint64(mod)) : uint32(res);
            } else {
                // DOT: accumulate
                uint64 acc = 0;
                for (uint256 k = 0; k < N; k++) {
                    acc += uint64(lanes[k]) * uint64(lanes[N + k]);
                    if (mod > 0) acc = acc % uint64(mod);
                }
                if (mod > 0) acc = acc % uint64(mod);
                expected = uint32(acc);
                // DOT only has one output
                _assertEq("validate", r[0], expected);
                return true;
            }

            _assertEq("validate", r[j], expected);
        }
        return true;
    }

    // ---------------------------------------------------------------
    //  Gas measurement: exact per-call
    // ---------------------------------------------------------------

    /// @notice Measure exact gas of a SINGLE staticcall to VECOP
    ///         Returns (gasBefore - gasAfter) which is the precise EVM cost
    function benchSingle(uint8 op, uint256 mod, uint256 N) external view returns (uint256 gasUsed) {
        uint32[] memory lanes = _buildLanes(N);
        uint256 inBit = _log2(N);
        bytes memory input = _buildInput(_opFlag(op), mod, inBit, inBit, 0, lanes);

        assembly {
            let ptr := add(input, 32)
            let len := mload(input)
            let outPtr := mload(0x40)
            let outLen := mul(N, 4)
            if lt(outLen, 4) { outLen := 4 }

            // Pre-expand memory so first call doesn't pay expansion
            mstore(add(outPtr, outLen), 0)

            let g0 := gas()
            let ok := staticcall(gas(), 0x20, ptr, len, outPtr, outLen)
            gasUsed := sub(g0, gas())
            if iszero(ok) { revert(0, 0) }
        }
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
