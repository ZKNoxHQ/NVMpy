// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title FalconNTT — Falcon-512 NTT via VECOP precompile (0x20)
/// @notice Optimized: pre-allocated buffers, in-place ops, zero alloc in loops
contract FalconNTT {

    uint32 constant Q     = 12289;
    uint256 constant N    = 512;
    uint256 constant LOGN = 9;
    uint256 constant HALF = 256;
    address constant VECOP = address(0x20);
    uint32 constant N_INV = 12265;

    bytes32 constant OP_ADD = bytes32(uint256(0x2B));
    bytes32 constant OP_SUB = bytes32(uint256(0x2D));
    bytes32 constant OP_MUL = bytes32(uint256(0x2A));

    bytes constant ZETAS_PACKED = hex"00000001000005c7000020360000141a000010260000199900002d2f00000519000016e400000c7b000004bc0000299300000e25000026100000225100000dd600001c8f00002aba00002301000016910000139f0000193d00001660000011ef00000bbe00002549000002330000246200000a4100002c4c000012d500000a4f00002f750000073d000002d60000120300002b680000109f00000ad00000066300000b9300001ce10000093e00002416000023ee00002fb000002c1900001f2100002220000012c500002bdb000008f600002546000012ee000023c2000021810000243b00000c8100001c2300002ad300000492000026f2000003bb00002ceb00002094000023210000095c0000116400001b0300000b150000008200001eff00002c4800000ea40000197a00002cc6000013cb0000276c00002f8b0000265500001f4b00000689000014d300001c8400002a9c000026240000105100002201000001e0000024e7000003fe00002ff80000169f00002de10000265d00002eae00002f7000001a5b000021cc00000d8300000aab000020a5000018ea00001ce70000292200000e7b000021930000143b00000d360000016300001087000009f40000235800002d2800000cd9000028240000232d000024c0000013e4000027d8000019860000121800001124000004ec0000014e0000097a000005940000296100000d480000095f00001447000023c100002439000000f300000bb80000029f00000dcb00002e2500000f9100001cd80000277f000029f900001a4a00002e5d0000235200000a7e00000b9900000f8a0000224b00001b2d000024d0000009420000203100002738000024bd00002b8000000c720000151f000027b30000065e00000cc70000202800002968000022dd0000113e00000b1f0000278300001114000025250000144b00001ce200002a350000270000001c4f00000fd5000025ac00002f900000133700000876000020b600002f61000023b400001eac000000030000059200001dd3000029100000067f000021cd0000134a00000a90000014ab0000149d0000049000002b4a000023510000085f00002bd800002e6d000012250000100000002e14000015440000094d00002a9f00000778000010f100002e4e00001370000029ba00002c960000213d00002c170000139300001f45000013e00000267c000021c3000024560000187b00000976000017970000088b00000a0600002a610000214e000024070000001b00001c250000066000001cec000003f90000102f00001d9700002f0f00002a000000218900000a7600001c6600002de000000ef900000ec200002e7b00000305000013ed00002bd6000026a0000001ba000024a1000019bf0000016200001d0400001394000009b100000415000024d60000283e0000295b0000221400002d7300001bab000015990000238200002fc9000018080000135400000190000006c00000191b000017f800001ada00000e3b00002ab20000153b000004e600002c340000281000000f9e0000287f000020da00002e2d0000206d00002e830000013c00001b2600001546000017cd00000e7e00001e8e000012b500001d74000015a100000ecd000000930000155000001ea000002be700001e490000154500000f1400002586000004a600002117000017e600001725000003fa0000224700000411000007b5000015c600002b030000092800000feb000014c3000010e4000013340000278800002df700001c2a000023430000188900002c8c00001c70000007a400002c1600000dcc00002f1000002fc70000045100002f73000016310000226c0000229300000b1c000003cf00001074000021ef000017b4000001a50000201100000e1000000cbf00001df1000017bd000012ae000019030000242c000015da00001f8c00002e090000025d000027030000155c000003f200000313000022670000147900002499000023ca00001fb8000013c100001da700000d7500001d550000080100001cd100002ad8000000c0000001af000029d6000009c90000171200002f6a000027b20000208c000024ea0000190f000002a50000185a00000d0800002fcd0000239b0000052b00000ace00000c4e0000052700002033000002c500001f710000220f00002cbe000018500000039a00002e480000201200000422000007a600001f1f000027e300002ba900000040000021b900002d56000026660000196b0000061e00000b840000263a000018e200001eb000000efa000014890000292e000023ce000024130000156e0000057c00002ebc0000047a00002c4d00000e90000020300000189b00000487000017d3000001270000168600002d750000214f00000b67000020510000201400000d0100001f370000257d000000a8000029c7000007aa000013f2000018b8000014b10000181a00000f740000055000002b5100001bc10000260600001817000024bf0000070d000007a200000803000017fe0000098f00000f7b00002dc10000229700002238000024a5000000da000026c8000028ce0000242b00001013000014d500002812000016f4000008e90000009c000025320000208000000f97000001c5000018ed00002e5f00002145000012a600001acc000012810000050d000027f8000014f90000237f00001e740000015e000005e8000028ea00001afa000005d1000009c40000062f000018cb00002b1200002fd0000018e6000005cb00000bc10000069d000002d3000000ae00000ab20000191500000a5f0000199a0000284a00000ead0000249400002ea600001d6f000028bf000001aa00000cf3";

    // ---------------------------------------------------------------
    //  Load zetas from bytecode (pure, ~5K gas)
    // ---------------------------------------------------------------

    function _loadZetas() internal pure returns (uint32[512] memory z) {
        bytes memory packed = ZETAS_PACKED;
        assembly {
            let src := add(packed, 32)
            let dst := z
            for { let i := 0 } lt(i, 64) { i := add(i, 1) } {
                let w := mload(add(src, mul(i, 32)))
                for { let j := 0 } lt(j, 8) { j := add(j, 1) } {
                    let v := and(shr(sub(224, mul(j, 32)), w), 0xffffffff)
                    mstore(add(dst, mul(add(mul(i, 8), j), 32)), v)
                }
            }
        }
    }

    // ---------------------------------------------------------------
    //  VECOP call — writes into pre-allocated out, reuses vecIn/vecOut
    // ---------------------------------------------------------------

    function _vecopInto(
        uint32[512] memory out,
        bytes32 op,
        uint256 inBit,
        uint256 outBit,
        uint256 outSide,
        uint32[512] memory lanes,
        bytes memory vecIn,
        bytes memory vecOut
    ) internal view {
        assembly {
            let iptr := add(vecIn, 32)
            mstore(iptr, op)
            mstore(add(iptr, 32), 12289)
            mstore(add(iptr, 64), inBit)
            mstore(add(iptr, 96), outBit)
            mstore(add(iptr, 128), outSide)

            // Pack 512 uint32 from 32-byte slots into 4-byte big-endian
            let lptr := lanes
            let dst := add(iptr, 160)
            for { let i := 0 } lt(i, 64) { i := add(i, 1) } {
                let w := 0
                let base := mul(mul(i, 8), 32)
                w := or(w, shl(224, mload(add(lptr, base))))
                w := or(w, shl(192, mload(add(lptr, add(base, 32)))))
                w := or(w, shl(160, mload(add(lptr, add(base, 64)))))
                w := or(w, shl(128, mload(add(lptr, add(base, 96)))))
                w := or(w, shl(96,  mload(add(lptr, add(base, 128)))))
                w := or(w, shl(64,  mload(add(lptr, add(base, 160)))))
                w := or(w, shl(32,  mload(add(lptr, add(base, 192)))))
                w := or(w,          mload(add(lptr, add(base, 224))))
                mstore(dst, w)
                dst := add(dst, 32)
            }

            // staticcall — output into vecOut
            let optr := add(vecOut, 32)
            let ok := staticcall(gas(), 0x20, iptr, 2208, optr, 2048)
            if iszero(ok) { revert(0, 0) }

            // Unpack into out
            let outptr := out
            for { let i := 0 } lt(i, 64) { i := add(i, 1) } {
                let w := mload(optr)
                let base2 := mul(mul(i, 8), 32)
                mstore(add(outptr, base2),              and(shr(224, w), 0xffffffff))
                mstore(add(outptr, add(base2, 32)),     and(shr(192, w), 0xffffffff))
                mstore(add(outptr, add(base2, 64)),     and(shr(160, w), 0xffffffff))
                mstore(add(outptr, add(base2, 96)),     and(shr(128, w), 0xffffffff))
                mstore(add(outptr, add(base2, 128)),    and(shr(96, w), 0xffffffff))
                mstore(add(outptr, add(base2, 160)),    and(shr(64, w), 0xffffffff))
                mstore(add(outptr, add(base2, 192)),    and(shr(32, w), 0xffffffff))
                mstore(add(outptr, add(base2, 224)),    and(w, 0xffffffff))
                optr := add(optr, 32)
            }
        }
    }

    // ---------------------------------------------------------------
    //  In-place merge: dst[i] = (i & (1<<s)) ? src1[i] : src0[i]
    // ---------------------------------------------------------------

    function _mergeInto(
        uint32[512] memory dst,
        uint32[512] memory src0,
        uint32[512] memory src1,
        uint256 s
    ) internal pure {
        uint256 mask = 1 << s;
        for (uint256 i = 0; i < 512; i++) {
            dst[i] = (i & mask) != 0 ? src1[i] : src0[i];
        }
    }

    // ---------------------------------------------------------------
    //  In-place prepareFwdMul: buf[bit_s=0]=zeta, buf[bit_s=1]=data
    // ---------------------------------------------------------------

    function _prepareFwdInto(
        uint32[512] memory buf,
        uint32[512] memory data,
        uint32[512] memory z,
        uint256 base,
        uint256 s
    ) internal pure {
        uint256 mask = 1 << s;
        for (uint256 i = 0; i < 512; i++) {
            if (i & mask != 0) {
                buf[i] = data[i];
            } else {
                buf[i] = z[base + (i >> (s + 1))];
            }
        }
    }

    // ---------------------------------------------------------------
    //  In-place prepareInvMul: buf[bit_s=0]=neg_zeta, buf[bit_s=1]=data
    // ---------------------------------------------------------------

    function _prepareInvInto(
        uint32[512] memory buf,
        uint32[512] memory data,
        uint32[512] memory z,
        uint256 kTop,
        uint256 s
    ) internal pure {
        uint256 mask = 1 << s;
        for (uint256 i = 0; i < 512; i++) {
            if (i & mask != 0) {
                buf[i] = data[i];
            } else {
                uint32 zv = z[kTop - (i >> (s + 1))];
                buf[i] = zv == 0 ? uint32(0) : Q - zv;
            }
        }
    }

    // ---------------------------------------------------------------
    //  Forward NTT — 9 layers, 27 VECOP calls, zero alloc in loop
    // ---------------------------------------------------------------

    function nttForward(uint32[512] memory lanes, uint32[512] memory z)
        internal view returns (uint32[512] memory result)
    {
        // Copy lanes to avoid modifying caller's input
        for (uint256 i = 0; i < 512; i++) result[i] = lanes[i];

        // Pre-allocate all working memory (once)
        uint32[512] memory bufA;
        uint32[512] memory bufB;
        uint32[512] memory bufC;
        bytes memory vecIn = new bytes(2208);
        bytes memory vecOut = new bytes(2048);

        for (uint256 layer = 0; layer < LOGN; layer++) {
            uint256 s = LOGN - 1 - layer;
            uint256 base = 1 << layer;

            _prepareFwdInto(bufA, result, z, base, s);
            _vecopInto(bufB, OP_MUL, s, s, 1, bufA, vecIn, vecOut);
            _mergeInto(bufC, result, bufB, s);
            _vecopInto(bufA, OP_ADD, s, s, 0, bufC, vecIn, vecOut);
            _vecopInto(bufB, OP_SUB, s, s, 1, bufC, vecIn, vecOut);
            _mergeInto(result, bufA, bufB, s);
        }
    }

    // ---------------------------------------------------------------
    //  Inverse NTT — 9 layers, 29 VECOP calls, zero alloc in loop
    // ---------------------------------------------------------------

    function nttInverse(uint32[512] memory lanes, uint32[512] memory z)
        internal view returns (uint32[512] memory result)
    {
        // Copy lanes to avoid modifying caller's input
        for (uint256 i = 0; i < 512; i++) result[i] = lanes[i];

        uint32[512] memory bufA;
        uint32[512] memory bufB;
        uint32[512] memory bufC;
        bytes memory vecIn = new bytes(2208);
        bytes memory vecOut = new bytes(2048);

        for (uint256 s = 0; s < LOGN; s++) {
            _vecopInto(bufA, OP_ADD, s, s, 0, result, vecIn, vecOut);
            _vecopInto(bufB, OP_SUB, s, s, 1, result, vecIn, vecOut);

            uint256 kTop = (1 << (LOGN - s)) - 1;
            _prepareInvInto(bufC, bufB, z, kTop, s);
            _vecopInto(bufB, OP_MUL, s, s, 1, bufC, vecIn, vecOut);

            _mergeInto(result, bufA, bufB, s);
        }

        // Scale by n^{-1} mod q — reuse bufA for input
        for (uint256 j = 0; j < HALF; j++) {
            bufA[j] = result[j];
            bufA[HALF + j] = N_INV;
        }
        _vecopInto(bufB, OP_MUL, LOGN - 1, LOGN - 1, 0, bufA, vecIn, vecOut);
        for (uint256 j = 0; j < HALF; j++) {
            result[j] = bufB[j];
        }

        for (uint256 j = 0; j < HALF; j++) {
            bufA[j] = result[HALF + j];
            bufA[HALF + j] = N_INV;
        }
        _vecopInto(bufB, OP_MUL, LOGN - 1, LOGN - 1, 0, bufA, vecIn, vecOut);
        for (uint256 j = 0; j < HALF; j++) {
            result[HALF + j] = bufB[j];
        }
    }

    // ---------------------------------------------------------------
    //  Pointwise ops
    // ---------------------------------------------------------------

    function pointwiseMul(
        uint32[512] memory a,
        uint32[512] memory b
    ) internal view returns (uint32[512] memory c) {
        uint32[512] memory bufIn;
        bytes memory vecIn = new bytes(2208);
        bytes memory vecOut = new bytes(2048);

        for (uint256 j = 0; j < HALF; j++) {
            bufIn[j] = a[j];
            bufIn[HALF + j] = b[j];
        }
        _vecopInto(c, OP_MUL, LOGN - 1, LOGN - 1, 0, bufIn, vecIn, vecOut);
        // c now has first half result — but we need full 512
        // Actually outSide=0 writes only to side 0 (first 256)
        // We need second half too

        for (uint256 j = 0; j < HALF; j++) {
            bufIn[j] = a[HALF + j];
            bufIn[HALF + j] = b[HALF + j];
        }
        uint32[512] memory tmp;
        _vecopInto(tmp, OP_MUL, LOGN - 1, LOGN - 1, 0, bufIn, vecIn, vecOut);
        for (uint256 j = 0; j < HALF; j++) {
            c[HALF + j] = tmp[j];
        }
    }

    function pointwiseAdd(
        uint32[512] memory a,
        uint32[512] memory b
    ) internal pure returns (uint32[512] memory c) {
        for (uint256 i = 0; i < N; i++) {
            uint256 s = uint256(a[i]) + uint256(b[i]);
            c[i] = uint32(s >= Q ? s - Q : s);
        }
    }

    function polyMul(
        uint32[512] memory a,
        uint32[512] memory b
    ) external view returns (uint32[512] memory c) {
        uint32[512] memory z = _loadZetas();
        uint32[512] memory nttA = nttForward(a, z);
        uint32[512] memory nttB = nttForward(b, z);
        uint32[512] memory nttC = pointwiseMul(nttA, nttB);
        c = nttInverse(nttC, z);
    }

    // ===============================================================
    //  uint256[] wrappers (for cross-contract comparison)
    // ===============================================================

    function nttFwdU256(uint256[] memory a) external view returns (uint256[] memory r) {
        uint32[512] memory z = _loadZetas();
        uint32[512] memory poly;
        for (uint256 i = 0; i < N; i++) poly[i] = uint32(a[i]);
        uint32[512] memory out = nttForward(poly, z);
        r = new uint256[](N);
        for (uint256 i = 0; i < N; i++) r[i] = uint256(out[i]);
    }

    function nttInvU256(uint256[] memory a) external view returns (uint256[] memory r) {
        uint32[512] memory z = _loadZetas();
        uint32[512] memory poly;
        for (uint256 i = 0; i < N; i++) poly[i] = uint32(a[i]);
        uint32[512] memory out = nttInverse(poly, z);
        r = new uint256[](N);
        for (uint256 i = 0; i < N; i++) r[i] = uint256(out[i]);
    }

    // ===============================================================
    //  GAS MEASUREMENT
    // ===============================================================

    function gasNttForward() external view returns (uint256 gasUsed) {
        uint32[512] memory z = _loadZetas();
        uint32[512] memory poly;
        for (uint256 i = 0; i < N; i++) {
            poly[i] = uint32((i * 37 + 5) % Q);
        }
        uint256 g0 = gasleft();
        nttForward(poly, z);
        gasUsed = g0 - gasleft();
    }

    function gasNttInverse() external view returns (uint256 gasUsed) {
        uint32[512] memory z = _loadZetas();
        uint32[512] memory poly;
        for (uint256 i = 0; i < N; i++) {
            poly[i] = uint32((i * 37 + 5) % Q);
        }
        uint32[512] memory nttPoly = nttForward(poly, z);
        uint256 g0 = gasleft();
        nttInverse(nttPoly, z);
        gasUsed = g0 - gasleft();
    }

    // ===============================================================
    //  TESTS
    // ===============================================================

    function testRoundtrip() external view returns (bool) {
        uint32[512] memory z = _loadZetas();
        uint32[512] memory poly;
        for (uint256 i = 0; i < N; i++) {
            poly[i] = uint32(i % Q);
        }
        uint32[512] memory nttPoly = nttForward(poly, z);
        uint32[512] memory recovered = nttInverse(nttPoly, z);
        for (uint256 i = 0; i < N; i++) {
            require(recovered[i] == uint32(i % Q), "roundtrip mismatch");
        }
        return true;
    }

    function testLinearity() external view returns (bool) {
        uint32[512] memory z = _loadZetas();
        uint32[512] memory a;
        uint32[512] memory b;
        for (uint256 i = 0; i < N; i++) {
            a[i] = uint32((i * 37 + 5) % Q);
            b[i] = uint32((i * 73 + 11) % Q);
        }
        uint32[512] memory ntt_apb = nttForward(pointwiseAdd(a, b), z);
        uint32[512] memory sum_ntt = pointwiseAdd(nttForward(a, z), nttForward(b, z));
        for (uint256 i = 0; i < N; i++) {
            require(ntt_apb[i] == sum_ntt[i], "linearity mismatch");
        }
        return true;
    }

    function testRange() external view returns (bool) {
        uint32[512] memory z = _loadZetas();
        uint32[512] memory poly;
        for (uint256 i = 0; i < N; i++) {
            poly[i] = uint32((i * 123 + 7) % Q);
        }
        uint32[512] memory nttPoly = nttForward(poly, z);
        for (uint256 i = 0; i < N; i++) {
            require(nttPoly[i] < Q, "NTT out of range");
        }
        uint32[512] memory recovered = nttInverse(nttPoly, z);
        for (uint256 i = 0; i < N; i++) {
            require(recovered[i] < Q, "iNTT out of range");
        }
        return true;
    }

    function testZero() external view returns (bool) {
        uint32[512] memory z = _loadZetas();
        uint32[512] memory zero;
        uint32[512] memory nttZero = nttForward(zero, z);
        for (uint256 i = 0; i < N; i++) {
            require(nttZero[i] == 0, "NTT(0) != 0");
        }
        uint32[512] memory inv = nttInverse(nttZero, z);
        for (uint256 i = 0; i < N; i++) {
            require(inv[i] == 0, "iNTT(0) != 0");
        }
        return true;
    }

    function testPolyMulIdentity() external view returns (bool) {
        uint32[512] memory z = _loadZetas();
        uint32[512] memory a;
        uint32[512] memory identity;
        for (uint256 i = 0; i < N; i++) {
            a[i] = uint32((i * 37 + 5) % Q);
        }
        identity[0] = 1;
        uint32[512] memory nttA = nttForward(a, z);
        uint32[512] memory nttI = nttForward(identity, z);
        uint32[512] memory nttC = pointwiseMul(nttA, nttI);
        uint32[512] memory c = nttInverse(nttC, z);
        for (uint256 i = 0; i < N; i++) {
            require(c[i] == a[i], "polyMul identity mismatch");
        }
        return true;
    }

    function testConvolution() external view returns (bool) {
        uint32[512] memory z = _loadZetas();
        uint32[512] memory a;
        uint32[512] memory b;
        a[0] = 1; a[1] = 2; a[2] = 3;
        b[0] = 4; b[1] = 5;
        uint32[512] memory nttA = nttForward(a, z);
        uint32[512] memory nttB = nttForward(b, z);
        uint32[512] memory nttC = pointwiseMul(nttA, nttB);
        uint32[512] memory c = nttInverse(nttC, z);
        require(c[0] == 4,  "conv[0]");
        require(c[1] == 13, "conv[1]");
        require(c[2] == 22, "conv[2]");
        require(c[3] == 15, "conv[3]");
        for (uint256 i = 4; i < N; i++) {
            require(c[i] == 0, "conv tail != 0");
        }
        return true;
    }

    function runAllTests() external view returns (string memory) {
        this.testRoundtrip();
        this.testLinearity();
        this.testRange();
        this.testZero();
        this.testPolyMulIdentity();
        this.testConvolution();
        return "ALL FALCON TESTS PASSED";
    }
}
