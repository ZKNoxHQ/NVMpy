// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title PermuteTest — test VECOP PERMUTE op (0x50 = 'P') on precompile 0x20
contract PermuteTest {

    address constant VECOP = address(0x20);

    function _buildInput(
        bytes32 opFlag,
        uint256 modulus,
        uint256 inBit,
        uint256 outBit,
        uint256 outSide,
        uint32[] memory lanes
    ) internal pure returns (bytes memory) {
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

    function _log2(uint256 n) internal pure returns (uint256 r) {
        while (n > 1) { n >>= 1; r++; }
    }

    bytes32 constant OP_P = bytes32(uint256(0x50));   // 'P'

    // ─────────────────────────────────────────────────────────────────
    //  Test 1: Identity permute — indices = [0,1,2,3], data = [10,20,30,40]
    //          Expected: C = [10,20,30,40]
    // ─────────────────────────────────────────────────────────────────
    function testIdentity() external view returns (bool) {
        uint32[] memory lanes = new uint32[](8);
        // A (indices, side=0) = [0, 1, 2, 3]
        lanes[0] = 0; lanes[1] = 1; lanes[2] = 2; lanes[3] = 3;
        // B (data, side=1)    = [10, 20, 30, 40]
        lanes[4] = 10; lanes[5] = 20; lanes[6] = 30; lanes[7] = 40;

        bytes memory input = _buildInput(OP_P, 0, 2, 2, 0, lanes);
        uint32[] memory r = _call(input);

        // outSide=0 → C written to side 0
        require(r[0] == 10, "id[0]");
        require(r[1] == 20, "id[1]");
        require(r[2] == 30, "id[2]");
        require(r[3] == 40, "id[3]");
        // side 1 preserved from input
        require(r[4] == 10, "preserve[4]");
        require(r[5] == 20, "preserve[5]");
        return true;
    }

    // ─────────────────────────────────────────────────────────────────
    //  Test 2: Reverse permute — indices = [3,2,1,0]
    //          data = [10,20,30,40] → C = [40,30,20,10]
    // ─────────────────────────────────────────────────────────────────
    function testReverse() external view returns (bool) {
        uint32[] memory lanes = new uint32[](8);
        lanes[0] = 3; lanes[1] = 2; lanes[2] = 1; lanes[3] = 0;
        lanes[4] = 10; lanes[5] = 20; lanes[6] = 30; lanes[7] = 40;

        bytes memory input = _buildInput(OP_P, 0, 2, 2, 0, lanes);
        uint32[] memory r = _call(input);

        require(r[0] == 40, "rev[0]");
        require(r[1] == 30, "rev[1]");
        require(r[2] == 20, "rev[2]");
        require(r[3] == 10, "rev[3]");
        return true;
    }

    // ─────────────────────────────────────────────────────────────────
    //  Test 3: Arbitrary permute — indices = [2,0,3,1]
    //          data = [100,200,300,400] → C = [300,100,400,200]
    // ─────────────────────────────────────────────────────────────────
    function testArbitrary() external view returns (bool) {
        uint32[] memory lanes = new uint32[](8);
        lanes[0] = 2; lanes[1] = 0; lanes[2] = 3; lanes[3] = 1;
        lanes[4] = 100; lanes[5] = 200; lanes[6] = 300; lanes[7] = 400;

        bytes memory input = _buildInput(OP_P, 0, 2, 2, 0, lanes);
        uint32[] memory r = _call(input);

        require(r[0] == 300, "arb[0]");
        require(r[1] == 100, "arb[1]");
        require(r[2] == 400, "arb[2]");
        require(r[3] == 200, "arb[3]");
        return true;
    }

    // ─────────────────────────────────────────────────────────────────
    //  Test 4: Out-of-bounds → 0
    //          indices = [0, 99, 1, 2], data = [10,20,30,40]
    //          C = [10, 0, 20, 30]
    // ─────────────────────────────────────────────────────────────────
    function testOutOfBounds() external view returns (bool) {
        uint32[] memory lanes = new uint32[](8);
        lanes[0] = 0; lanes[1] = 99; lanes[2] = 1; lanes[3] = 2;
        lanes[4] = 10; lanes[5] = 20; lanes[6] = 30; lanes[7] = 40;

        bytes memory input = _buildInput(OP_P, 0, 2, 2, 0, lanes);
        uint32[] memory r = _call(input);

        require(r[0] == 10, "oob[0]");
        require(r[1] == 0,  "oob[1]");
        require(r[2] == 20, "oob[2]");
        require(r[3] == 30, "oob[3]");
        return true;
    }

    // ─────────────────────────────────────────────────────────────────
    //  Test 5: Broadcast (duplicate) — indices = [2,2,2,2]
    //          data = [10,20,30,40] → C = [30,30,30,30]
    // ─────────────────────────────────────────────────────────────────
    function testBroadcast() external view returns (bool) {
        uint32[] memory lanes = new uint32[](8);
        lanes[0] = 2; lanes[1] = 2; lanes[2] = 2; lanes[3] = 2;
        lanes[4] = 10; lanes[5] = 20; lanes[6] = 30; lanes[7] = 40;

        bytes memory input = _buildInput(OP_P, 0, 2, 2, 0, lanes);
        uint32[] memory r = _call(input);

        require(r[0] == 30, "bc[0]");
        require(r[1] == 30, "bc[1]");
        require(r[2] == 30, "bc[2]");
        require(r[3] == 30, "bc[3]");
        return true;
    }

    // ─────────────────────────────────────────────────────────────────
    //  Test 6: Scatter to side 1 — C replaces odd positions
    // ─────────────────────────────────────────────────────────────────
    function testScatterSide1() external view returns (bool) {
        uint32[] memory lanes = new uint32[](8);
        lanes[0] = 1; lanes[1] = 0; lanes[2] = 3; lanes[3] = 2;
        lanes[4] = 10; lanes[5] = 20; lanes[6] = 30; lanes[7] = 40;

        bytes memory input = _buildInput(OP_P, 0, 2, 2, 1, lanes);
        uint32[] memory r = _call(input);

        // outSide=1: C written to side1, side0 preserved from input
        // side0 preserved: r[0..3] = original lanes[0..3] = [1,0,3,2]
        require(r[0] == 1, "s1_pres[0]");
        require(r[1] == 0, "s1_pres[1]");
        require(r[2] == 3, "s1_pres[2]");
        require(r[3] == 2, "s1_pres[3]");
        // side1 = C = [20,10,40,30]
        require(r[4] == 20, "s1_c[4]");
        require(r[5] == 10, "s1_c[5]");
        require(r[6] == 40, "s1_c[6]");
        require(r[7] == 30, "s1_c[7]");
        return true;
    }

    // ─────────────────────────────────────────────────────────────────
    //  Test 7: Large N=256 — reverse permute
    // ─────────────────────────────────────────────────────────────────
    function testLargeReverse() external view returns (bool) {
        uint256 N = 256;
        uint32[] memory lanes = new uint32[](2 * N);
        // A = indices: reverse
        for (uint256 i = 0; i < N; i++) {
            lanes[i] = uint32(N - 1 - i);
        }
        // B = data: [0, 1, 2, ..., 255]
        for (uint256 i = 0; i < N; i++) {
            lanes[N + i] = uint32(i);
        }

        uint256 inBit = _log2(N);
        bytes memory input = _buildInput(OP_P, 0, inBit, inBit, 0, lanes);
        uint32[] memory r = _call(input);

        // C[j] = B[N-1-j] = N-1-j
        for (uint256 j = 0; j < N; j++) {
            require(r[j] == uint32(N - 1 - j), "large rev");
        }
        return true;
    }

    // ─────────────────────────────────────────────────────────────────
    //  Test 8: Bit-interleaved gather + permute (NTT resplit pattern)
    //          N=4, inBit=0 (interleaved): A = even indices, B = odd indices
    //          Permute A indices into B data
    // ─────────────────────────────────────────────────────────────────
    function testBitGatherPermute() external view returns (bool) {
        // 8 lanes, inBit=0: A = lanes[0,2,4,6], B = lanes[1,3,5,7]
        uint32[] memory lanes = new uint32[](8);
        // indices at even positions:  [2, 0, 3, 1]
        lanes[0] = 2; lanes[2] = 0; lanes[4] = 3; lanes[6] = 1;
        // data at odd positions:      [10, 20, 30, 40]
        lanes[1] = 10; lanes[3] = 20; lanes[5] = 30; lanes[7] = 40;

        bytes memory input = _buildInput(OP_P, 0, 0, 0, 0, lanes);
        uint32[] memory r = _call(input);

        // C[j] = B[A[j]]: [30, 10, 40, 20]
        // outSide=0 → written to even positions
        require(r[0] == 30, "bg[0]");
        require(r[2] == 10, "bg[2]");
        require(r[4] == 40, "bg[4]");
        require(r[6] == 20, "bg[6]");
        // odd positions preserved
        require(r[1] == 10, "bg_p[1]");
        require(r[3] == 20, "bg_p[3]");
        return true;
    }

    // ─────────────────────────────────────────────────────────────────
    //  Gas benchmark
    // ─────────────────────────────────────────────────────────────────
    function benchPermute256() external view returns (uint256 gasUsed) {
        uint256 N = 256;
        uint32[] memory lanes = new uint32[](2 * N);
        for (uint256 i = 0; i < N; i++) {
            lanes[i] = uint32(N - 1 - i);
            lanes[N + i] = uint32(i * 7 + 3);
        }
        uint256 inBit = _log2(N);
        bytes memory input = _buildInput(OP_P, 0, inBit, inBit, 0, lanes);

        assembly {
            let ptr := add(input, 32)
            let len := mload(input)
            let outPtr := mload(0x40)
            mstore(add(outPtr, mul(N, 4)), 0)   // pre-expand
            let g0 := gas()
            let ok := staticcall(gas(), 0x20, ptr, len, outPtr, mul(N, 4))
            gasUsed := sub(g0, gas())
            if iszero(ok) { revert(0, 0) }
        }
    }

    // ─────────────────────────────────────────────────────────────────
    //  Run all
    // ─────────────────────────────────────────────────────────────────
    function runAll() external view returns (string memory) {
        this.testIdentity();
        this.testReverse();
        this.testArbitrary();
        this.testOutOfBounds();
        this.testBroadcast();
        this.testScatterSide1();
        this.testLargeReverse();
        this.testBitGatherPermute();
        return "ALL PERMUTE TESTS PASSED";
    }
}
