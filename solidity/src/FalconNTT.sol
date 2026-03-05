// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title FalconNTT — Falcon-512 NTT via VECOP precompile (0x20)
/// @notice Optimized: twiddles loaded once, assembly serialization
contract FalconNTT {

    uint32 constant Q     = 12289;
    uint256 constant N    = 512;
    uint256 constant LOGN = 9;
    uint256 constant HALF = 256;
    address constant VECOP = address(0x20);

    bytes32 constant OP_ADD = bytes32(uint256(0x2B));
    bytes32 constant OP_SUB = bytes32(uint256(0x2D));
    bytes32 constant OP_MUL = bytes32(uint256(0x2A));

    // Storage: twiddles + n_inv
    uint32[512] public zetas;
    uint32 public nInv;

    // ---------------------------------------------------------------
    //  Constructor
    // ---------------------------------------------------------------

    constructor() {
        uint256 q = Q;
        uint256 psi = _powMod(11, (q - 1) / (2 * N), q);
        for (uint256 k = 0; k < N; k++) {
            zetas[k] = uint32(_powMod(psi, _bitReverse(k, LOGN), q));
        }
        nInv = uint32(_powMod(N, q - 2, q));
    }

    function _powMod(uint256 base, uint256 exp, uint256 mod) internal pure returns (uint256) {
        uint256 r = 1;
        base = base % mod;
        while (exp > 0) {
            if (exp & 1 == 1) r = (r * base) % mod;
            base = (base * base) % mod;
            exp >>= 1;
        }
        return r;
    }

    function _bitReverse(uint256 v, uint256 bits) internal pure returns (uint256 r) {
        for (uint256 i = 0; i < bits; i++) {
            r = (r << 1) | (v & 1);
            v >>= 1;
        }
    }

    // ---------------------------------------------------------------
    //  Load all twiddles from storage into memory (once)
    // ---------------------------------------------------------------

    function _loadZetas() internal view returns (uint32[512] memory z) {
        // Batch SLOAD — 16 slots of 32 bytes = 16 × uint256 = 512 × uint32
        // But Solidity stores uint32[512] as 512 individual slots (1 per uint32)
        // So we must load all 512. With warm slots after first access this is
        // 512 × 2100 (cold) = 1.075M gas — unavoidable for storage.
        for (uint256 i = 0; i < 512; i++) {
            z[i] = zetas[i];
        }
    }

    /// @notice Return all twiddles for hardcoding
    function getZetas() external view returns (uint32[512] memory) {
        return _loadZetas();
    }

    /// @notice Return n_inv for hardcoding
    function getNInv() external view returns (uint32) {
        return nInv;
    }

    /// @notice Measure gas of a single NTT forward (excluding zetas load)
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

    /// @notice Measure gas of a single NTT inverse (excluding zetas load)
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

    // ---------------------------------------------------------------
    //  VECOP call — assembly-optimized serialization
    // ---------------------------------------------------------------

    function _vecop(
        bytes32 op,
        uint256 inBit,
        uint256 outBit,
        uint256 outSide,
        uint32[512] memory lanes
    ) internal view returns (uint32[512] memory out) {
        // Input: 160-byte header + 2048 bytes lanes = 2208 bytes
        // Output: up to 2048 bytes
        bytes memory input = new bytes(2208);
        bytes memory ret;
        bool ok;

        assembly {
            let iptr := add(input, 32)
            // Header
            mstore(iptr, op)
            mstore(add(iptr, 32), Q)
            mstore(add(iptr, 64), inBit)
            mstore(add(iptr, 96), outBit)
            mstore(add(iptr, 128), outSide)

            // Pack lanes as big-endian uint32 — 8 per uint256 word
            let lptr := lanes  // fixed array: no length prefix
            let dst := add(iptr, 160)
            for { let i := 0 } lt(i, 512) { i := add(i, 8) } {
                // Read 8 uint32 values and pack into big-endian
                let w := 0
                for { let j := 0 } lt(j, 8) { j := add(j, 1) } {
                    let v := mload(add(lptr, mul(add(i, j), 32)))
                    // Shift v into position: byte (j*4) from left
                    w := or(w, shl(sub(224, mul(j, 32)), v))
                }
                mstore(dst, w)
                dst := add(dst, 32)
            }

            // Allocate return buffer
            ret := mload(0x40)
            mstore(ret, 2048)  // length
            mstore(0x40, add(ret, 2080))  // update free memory pointer

            // staticcall
            ok := staticcall(gas(), 0x20, iptr, 2208, add(ret, 32), 2048)
        }
        require(ok, "VECOP failed");

        // Decode output — 8 uint32 per 32-byte word
        assembly {
            let rptr := add(ret, 32)
            let optr := out  // fixed array: no length prefix
            for { let i := 0 } lt(i, 512) { i := add(i, 8) } {
                let w := mload(rptr)
                for { let j := 0 } lt(j, 8) { j := add(j, 1) } {
                    let v := and(shr(sub(224, mul(j, 32)), w), 0xffffffff)
                    mstore(add(optr, mul(add(i, j), 32)), v)
                }
                rptr := add(rptr, 32)
            }
        }
    }

    // ---------------------------------------------------------------
    //  merge_by_bit — pick bit_s=0 from src0, bit_s=1 from src1
    // ---------------------------------------------------------------

    function _mergeByBit(
        uint32[512] memory src0,
        uint32[512] memory src1,
        uint256 s
    ) internal pure returns (uint32[512] memory dst) {
        uint256 mask = 1 << s;
        for (uint256 i = 0; i < 512; i++) {
            dst[i] = (i & mask) != 0 ? src1[i] : src0[i];
        }
    }

    // ---------------------------------------------------------------
    //  prepare_fwd_mul — twiddles on bit_s=0, data on bit_s=1
    // ---------------------------------------------------------------

    function _prepareFwdMul(
        uint32[512] memory data,
        uint32[512] memory z,
        uint256 base,
        uint256 s
    ) internal pure returns (uint32[512] memory buf) {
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
    //  prepare_inv_mul — neg_twiddles on bit_s=0, data on bit_s=1
    // ---------------------------------------------------------------

    function _prepareInvMul(
        uint32[512] memory data,
        uint32[512] memory z,
        uint256 kTop,
        uint256 s
    ) internal pure returns (uint32[512] memory buf) {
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
    //  Forward NTT — 9 layers × 3 VECOP = 27 calls
    // ---------------------------------------------------------------

    function nttForward(uint32[512] memory lanes, uint32[512] memory z)
        internal view returns (uint32[512] memory)
    {
        for (uint256 layer = 0; layer < LOGN; layer++) {
            uint256 s = LOGN - 1 - layer;
            uint256 base = 1 << layer;

            uint32[512] memory mulBuf = _prepareFwdMul(lanes, z, base, s);
            uint32[512] memory tBuf = _vecop(OP_MUL, s, s, 1, mulBuf);

            uint32[512] memory asBuf = _mergeByBit(lanes, tBuf, s);

            uint32[512] memory addOut = _vecop(OP_ADD, s, s, 0, asBuf);
            uint32[512] memory subOut = _vecop(OP_SUB, s, s, 1, asBuf);

            lanes = _mergeByBit(addOut, subOut, s);
        }
        return lanes;
    }

    // ---------------------------------------------------------------
    //  Inverse NTT — 9 layers × 3 VECOP + 2 scaling = 29 calls
    // ---------------------------------------------------------------

    function nttInverse(uint32[512] memory lanes, uint32[512] memory z)
        internal view returns (uint32[512] memory)
    {
        for (uint256 s = 0; s < LOGN; s++) {
            uint32[512] memory addOut = _vecop(OP_ADD, s, s, 0, lanes);
            uint32[512] memory subOut = _vecop(OP_SUB, s, s, 1, lanes);

            uint256 kTop = (1 << (LOGN - s)) - 1;
            uint32[512] memory mulBuf = _prepareInvMul(subOut, z, kTop, s);
            uint32[512] memory mulOut = _vecop(OP_MUL, s, s, 1, mulBuf);

            lanes = _mergeByBit(addOut, mulOut, s);
        }

        // Scale by n^{-1} mod q
        uint32 inv = nInv;
        uint32[512] memory scIn;
        for (uint256 j = 0; j < HALF; j++) {
            scIn[j] = lanes[j];
            scIn[HALF + j] = inv;
        }
        uint32[512] memory scOut = _vecop(OP_MUL, LOGN - 1, LOGN - 1, 0, scIn);
        for (uint256 j = 0; j < HALF; j++) {
            lanes[j] = scOut[j];
        }

        for (uint256 j = 0; j < HALF; j++) {
            scIn[j] = lanes[HALF + j];
            scIn[HALF + j] = inv;
        }
        scOut = _vecop(OP_MUL, LOGN - 1, LOGN - 1, 0, scIn);
        for (uint256 j = 0; j < HALF; j++) {
            lanes[HALF + j] = scOut[j];
        }

        return lanes;
    }

    // ---------------------------------------------------------------
    //  Pointwise multiply — 2 VECOP calls
    // ---------------------------------------------------------------

    function pointwiseMul(
        uint32[512] memory a,
        uint32[512] memory b
    ) internal view returns (uint32[512] memory c) {
        uint32[512] memory bufIn;
        for (uint256 j = 0; j < HALF; j++) {
            bufIn[j] = a[j];
            bufIn[HALF + j] = b[j];
        }
        uint32[512] memory bufOut = _vecop(OP_MUL, LOGN - 1, LOGN - 1, 0, bufIn);
        for (uint256 j = 0; j < HALF; j++) {
            c[j] = bufOut[j];
        }

        for (uint256 j = 0; j < HALF; j++) {
            bufIn[j] = a[HALF + j];
            bufIn[HALF + j] = b[HALF + j];
        }
        bufOut = _vecop(OP_MUL, LOGN - 1, LOGN - 1, 0, bufIn);
        for (uint256 j = 0; j < HALF; j++) {
            c[HALF + j] = bufOut[j];
        }
    }

    // ---------------------------------------------------------------
    //  Pointwise add (pure, no precompile)
    // ---------------------------------------------------------------

    function pointwiseAdd(
        uint32[512] memory a,
        uint32[512] memory b
    ) internal pure returns (uint32[512] memory c) {
        for (uint256 i = 0; i < N; i++) {
            uint256 s = uint256(a[i]) + uint256(b[i]);
            c[i] = uint32(s >= Q ? s - Q : s);
        }
    }

    // ---------------------------------------------------------------
    //  Full polynomial multiply
    // ---------------------------------------------------------------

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
            require(nttPoly[i] < Q, "NTT output out of range");
        }

        uint32[512] memory recovered = nttInverse(nttPoly, z);
        for (uint256 i = 0; i < N; i++) {
            require(recovered[i] < Q, "iNTT output out of range");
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
