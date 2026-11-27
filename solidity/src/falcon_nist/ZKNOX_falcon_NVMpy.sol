// SPDX-License-Identifier: MIT
// Copyright (C) 2025-2026 - ZKNOX
pragma solidity ^0.8.25;

import "../ethfalcon/ZKNOX_NTT_NVMpy_Fast.sol";

// ZKNOX_falcon_NVMpy — NIST-compliant Falcon-512 signature verifier accelerated
// by the NVMpy precompile (0x20) and the SHAKE-256 precompile (0x21).
//
// Same external ABI as the pure-Yul ZKNOX_falcon from the falcon repo;
// drop-in replacement.
//
// Difference from ZKNOX_ethfalcon_NVMpy: this verifier uses SHAKE-256 (NIST FIPS
// 202) for the hash-to-point step instead of the gas-optimized Keccak-CTR
// variant used by ETHFALCON. SHAKE-256 is delegated to the precompile at 0x21.
//
// All NTT logic is inlined via the ZKNOX_NTT_NVMpy_Fast abstract contract,
// keeps coefficients in packed uint32 BE form throughout the HALFMUL chain,
// and runs the entire pipeline in a single 32 KB scratch buffer with no
// cross-contract calls.
contract ZKNOX_falcon_NVMpy is ZKNOX_NTT_NVMpy_Fast {
    uint256 internal constant FALCON_QS1 = 6144;
    uint256 internal constant FALCON_SIG_BOUND = 34034726;
    uint256 internal constant FALCON_S256 = 32;

    function verify(
        bytes memory h,
        bytes memory salt,
        uint256[] memory s2,
        uint256[] memory ntth
    ) external view returns (bool) {
        if (salt.length != 40) revert("invalid salt length");
        if (s2.length != FALCON_S256) revert("invalid s2 length");
        if (ntth.length != FALCON_S256) revert("invalid ntth length");
        if (!_compactBelowQ(s2) || !_compactBelowQ(ntth)) return false;

        // Single scratch buffer (B). hashed is written in expanded form
        // (16 KB, 512 × uint256) at B+18432 — this is the fastest writer and
        // incurs no calldata cost (hashed stays in contract memory).
        uint256 B;
        assembly ("memory-safe") {
            B := mload(0x40)
            mstore(0x40, add(B, 34816))   // 14688 NTT + 3744 pad + 16384 hashed
        }
        uint256 hashedOff = B + 18432;

        _hashToPointNIST_inline(salt, h, hashedOff);

        _unpackCompactToU32(s2, B + 2144);
        _nttFwdPacked(B);
        _unpackCompactToU32(ntth, B + 4192);
        _vecMulModPacked(B);
        assembly ("memory-safe") { mcopy(add(B, 2144), add(B, 8288), 2048) }
        _nttInvPacked(B);

        return _normalizeExpanded(B + 2144, s2, hashedOff);
    }

    // ───── verifyCore: verify without hashToPoint (hashed precomputed) ─────
    // `hashed` is in compact form (uint256[32], 1024 bytes), same packed
    // representation as falcon's signature compact format. Saves ~50K gas
    // vs the old uint256[](512) expanded API by avoiding 16 KB of calldata
    // and matching the format the rest of the pipeline already uses.
    function verifyCore(
        uint256[] memory s2,
        uint256[] memory ntth,
        uint256[] memory hashed
    ) external view returns (bool) {
        if (s2.length != FALCON_S256) revert("invalid s2 length");
        if (ntth.length != FALCON_S256) revert("invalid ntth length");
        if (hashed.length != FALCON_S256) revert("invalid hashed length");
        if (!_compactBelowQ(s2) || !_compactBelowQ(ntth)) return false;

        uint256 B;
        assembly ("memory-safe") {
            B := mload(0x40)
            mstore(0x40, add(B, 16384))
        }

        _unpackCompactToU32(s2, B + 2144);
        _nttFwdPacked(B);
        _unpackCompactToU32(ntth, B + 4192);
        _vecMulModPacked(B);
        assembly ("memory-safe") { mcopy(add(B, 2144), add(B, 8288), 2048) }
        _nttInvPacked(B);

        uint256 hashedCpctPtr;
        assembly ("memory-safe") { hashedCpctPtr := add(hashed, 32) }
        return _normalizePackedAndS2(B + 2144, s2, hashedCpctPtr);
    }

    // ───── nttForward: standalone NTT forward on uint256[](512) ─────
    // Input: 512 coefficients (each value in [0, Q)). Output: NTT-domain
    // coefficients, bit-exact with falcon's stateless ZKNOX_NTTFW.
    function nttForward(uint256[] memory a) external view returns (uint256[] memory result) {
        if (a.length != N) revert("invalid input length");
        result = new uint256[](N);

        uint256 B;
        assembly ("memory-safe") {
            B := mload(0x40)
            mstore(0x40, add(B, 14720))
        }

        _packExpandedToU32(a, B + 2144);
        _nttFwdPacked(B);
        _unpackU32ToExpanded(B + 2144, result);
    }

    // ───── nttInverse: standalone NTT inverse on uint256[](512) ─────
    // Input: NTT-domain coefficients. Output: time-domain coefficients
    // (already scaled by N^-1, fused into the s=8 layer's twiddle).
    function nttInverse(uint256[] memory a) external view returns (uint256[] memory result) {
        if (a.length != N) revert("invalid input length");
        result = new uint256[](N);

        uint256 B;
        assembly ("memory-safe") {
            B := mload(0x40)
            mstore(0x40, add(B, 14720))
        }

        _packExpandedToU32(a, B + 2144);
        _nttInvPacked(B);
        _unpackU32ToExpanded(B + 2144, result);
    }

    // ───── halfMul: NTT-accelerated negacyclic poly mul, compact I/O ─────
    // Computes Compact(NTTINV(NTT(Expand(s2)) × Expand(ntth))) where ntth is
    // already in NTT domain. Bit-exact with _ZKNOX_NTT_HALFMUL_Compact from
    // the falcon repo.
    function halfMul(uint256[] memory s2, uint256[] memory ntth)
        external view returns (uint256[] memory result)
    {
        if (s2.length != FALCON_S256) revert("invalid s2 length");
        if (ntth.length != FALCON_S256) revert("invalid ntth length");
        result = new uint256[](FALCON_S256);

        uint256 B;
        assembly ("memory-safe") {
            B := mload(0x40)
            mstore(0x40, add(B, 16384))
        }

        _unpackCompactToU32(s2, B + 2144);
        _nttFwdPacked(B);
        _unpackCompactToU32(ntth, B + 4192);
        _vecMulModPacked(B);
        assembly ("memory-safe") { mcopy(add(B, 2144), add(B, 8288), 2048) }
        _nttInvPacked(B);

        _packU32ToCompact(B + 2144, result);
    }

    // ─────────────────────────────────────────────────────────────────────
    // PACKED-INPUT VARIANTS: s2 and ntth already in NVMpy's native
    // packed uint32 big-endian format (2048 bytes each = 512 × 4 bytes).
    // Skipping _unpackCompactToU32 saves ~15K gas per unpack avoided.
    //
    // Intended for applications that can store signatures and public keys
    // in the packed format directly (not backward-compatible with the
    // classic ETHFALCON compact format).
    // ─────────────────────────────────────────────────────────────────────

    // verifyPacked: same as verify, but s2 and ntth are pre-packed.
    function verifyPacked(
        bytes memory h,
        bytes memory salt,
        bytes memory s2Packed,
        bytes memory ntthPacked
    ) external view returns (bool) {
        if (salt.length != 40) revert("invalid salt length");
        if (s2Packed.length != 2048) revert("invalid s2 length");
        if (ntthPacked.length != 2048) revert("invalid ntth length");
        if (!_packedBelowQ(s2Packed) || !_packedBelowQ(ntthPacked)) return false;

        uint256 B;
        assembly ("memory-safe") {
            B := mload(0x40)
            mstore(0x40, add(B, 34816))
        }
        uint256 hashedOff = B + 18432;

        _hashToPointNIST_inline(salt, h, hashedOff);

        // Direct memcpy of the pre-packed inputs into NTT slots (no unpack).
        assembly ("memory-safe") { mcopy(add(B, 2144), add(s2Packed, 32), 2048) }
        _nttFwdPacked(B);
        // the forward NTT uses B+4192.. as scratch: load the key after it
        assembly ("memory-safe") { mcopy(add(B, 4192), add(ntthPacked, 32), 2048) }
        _vecMulModPacked(B);
        assembly ("memory-safe") { mcopy(add(B, 2144), add(B, 8288), 2048) }
        _nttInvPacked(B);

        // Read s2 from the packed buffer (not re-unpacked) for Pass 2.
        uint256 s2Ptr;
        assembly ("memory-safe") { s2Ptr := add(s2Packed, 32) }
        return _normalizeAllPacked(B + 2144, s2Ptr, hashedOff);
    }

    // verifyCorePacked: verify without hashToPoint, fully packed I/O.
    // Represents the floor cost of NVMpy signature verification: all of
    // s2, ntth, hashed are in packed uint32 BE format (2048 bytes each).
    // No unpack, no hashToPoint, pure kernel + normalize.
    function verifyCorePacked(
        bytes memory s2Packed,
        bytes memory ntthPacked,
        bytes memory hashedPacked
    ) external view returns (bool) {
        if (s2Packed.length != 2048) revert("invalid s2 length");
        if (ntthPacked.length != 2048) revert("invalid ntth length");
        if (hashedPacked.length != 2048) revert("invalid hashed length");
        if (!_packedBelowQ(s2Packed) || !_packedBelowQ(ntthPacked)) return false;

        uint256 B;
        assembly ("memory-safe") {
            B := mload(0x40)
            mstore(0x40, add(B, 16384))
        }

        assembly ("memory-safe") { mcopy(add(B, 2144), add(s2Packed, 32), 2048) }
        _nttFwdPacked(B);
        // the forward NTT uses B+4192.. as scratch: load the key after it
        assembly ("memory-safe") { mcopy(add(B, 4192), add(ntthPacked, 32), 2048) }
        _vecMulModPacked(B);
        assembly ("memory-safe") { mcopy(add(B, 2144), add(B, 8288), 2048) }
        _nttInvPacked(B);

        uint256 s2Ptr;
        uint256 hashedPtr;
        assembly ("memory-safe") {
            s2Ptr := add(s2Packed, 32)
            hashedPtr := add(hashedPacked, 32)
        }
        return _normalizeFullyPacked(B + 2144, s2Ptr, hashedPtr);
    }

    // halfMulPacked: NTT(s2) · ntth → iNTT, all in packed uint32 BE format.
    // Returns 2048 bytes (512 × uint32 BE) — caller converts if needed.
    function halfMulPacked(bytes memory s2Packed, bytes memory ntthPacked)
        external view returns (bytes memory result)
    {
        if (s2Packed.length != 2048) revert("invalid s2 length");
        if (ntthPacked.length != 2048) revert("invalid ntth length");
        result = new bytes(2048);

        uint256 B;
        assembly ("memory-safe") {
            B := mload(0x40)
            mstore(0x40, add(B, 16384))
        }

        assembly ("memory-safe") { mcopy(add(B, 2144), add(s2Packed, 32), 2048) }
        _nttFwdPacked(B);
        // the forward NTT uses B+4192.. as scratch: load the key after it
        assembly ("memory-safe") { mcopy(add(B, 4192), add(ntthPacked, 32), 2048) }
        _vecMulModPacked(B);
        assembly ("memory-safe") { mcopy(add(B, 2144), add(B, 8288), 2048) }
        _nttInvPacked(B);

        assembly ("memory-safe") {
            mcopy(add(result, 32), add(B, 2144), 2048)
        }
    }

    // Normalize variant where BOTH s1 and s2 are read from packed uint32 BE
    // buffers (s1Packed / s2Packed), and hashed is read from expanded
    // uint256[] memory (hashedOff).
    function _normalizeAllPacked(uint256 s1Packed, uint256 s2Packed, uint256 hashedOff)
        internal pure returns (bool result)
    {
        assembly ("memory-safe") {
            let norm := 0

            // Pass 1: hashed[i] - s1[i] (mod Q), centered, squared
            for { let i := 0 } lt(i, 512) { i := add(i, 1) } {
                let s1i := and(mload(add(s1Packed, sub(shl(2, i), 28))), 0xFFFFFFFF)
                let diff := addmod(mload(add(hashedOff, shl(5, i))), sub(12289, s1i), 12289)
                let cond := gt(diff, 6144)
                diff := add(mul(cond, sub(12289, diff)), mul(sub(1, cond), diff))
                norm := add(norm, mul(diff, diff))
            }

            // Pass 2: s2 packed uint32 BE (direct read, no compact expand)
            for { let i := 0 } lt(i, 512) { i := add(i, 1) } {
                let coeff := and(mload(add(s2Packed, sub(shl(2, i), 28))), 0xFFFFFFFF)
                let cond := gt(coeff, 6144)
                let centered := add(mul(cond, sub(12289, coeff)), mul(sub(1, cond), coeff))
                norm := add(norm, mul(centered, centered))
            }

            result := gt(34034726, norm)
        }
    }

    // Normalize variant where s1, s2, AND hashed are all read from packed
    // uint32 BE buffers. Minimal memory footprint + fastest reads. Used by
    // verifyCorePacked, which receives hashed via calldata in packed form.
    function _normalizeFullyPacked(uint256 s1Packed, uint256 s2Packed, uint256 hashedPacked)
        internal pure returns (bool result)
    {
        assembly ("memory-safe") {
            let norm := 0

            // Pass 1: hashed[i] - s1[i] (mod Q), centered, squared
            // Both operands read as uint32 BE lanes (4 bytes each).
            for { let i := 0 } lt(i, 512) { i := add(i, 1) } {
                let off := sub(shl(2, i), 28)
                let s1i := and(mload(add(s1Packed, off)),     0xFFFFFFFF)
                let hi  := and(mload(add(hashedPacked, off)), 0xFFFFFFFF)
                let diff := addmod(hi, sub(12289, s1i), 12289)
                let cond := gt(diff, 6144)
                diff := add(mul(cond, sub(12289, diff)), mul(sub(1, cond), diff))
                norm := add(norm, mul(diff, diff))
            }

            // Pass 2: s2 from packed uint32 BE
            for { let i := 0 } lt(i, 512) { i := add(i, 1) } {
                let coeff := and(mload(add(s2Packed, sub(shl(2, i), 28))), 0xFFFFFFFF)
                let cond := gt(coeff, 6144)
                let centered := add(mul(cond, sub(12289, coeff)), mul(sub(1, cond), coeff))
                norm := add(norm, mul(centered, centered))
            }

            result := gt(34034726, norm)
        }
    }

    // ─────────────────────────────────────────────────────────────────────
    // ISOLATED COST METERS (use gasleft() to measure ONLY the precompile-
    // backed kernel cost, excluding calldata decoding, output encoding,
    // memory allocation for return values, and pack/unpack format converters.
    // Returns the raw EVM execution gas of the kernel.
    // ─────────────────────────────────────────────────────────────────────

    // Cost of _nttFwdPacked alone (the precompile-driven NTT forward kernel)
    function gasNttFwdPacked() external view returns (uint256 g) {
        uint256 B;
        assembly ("memory-safe") {
            B := mload(0x40)
            mstore(0x40, add(B, 14720))
        }
        // Fill with arbitrary data so the precompile has work to do.
        // Use a fixed pattern: byte i = (i mod 256). Doesn't matter for gas.
        assembly ("memory-safe") {
            let dst := add(B, 2144)
            for { let i := 0 } lt(i, 64) { i := add(i, 1) } {
                mstore(add(dst, mul(i, 32)),
                    0x0000100100001002000010030000100400001005000010060000100700001008)
            }
        }
        uint256 g0 = gasleft();
        _nttFwdPacked(B);
        g = g0 - gasleft();
    }

    // Cost of _nttInvPacked alone
    function gasNttInvPacked() external view returns (uint256 g) {
        uint256 B;
        assembly ("memory-safe") {
            B := mload(0x40)
            mstore(0x40, add(B, 14720))
        }
        assembly ("memory-safe") {
            let dst := add(B, 2144)
            for { let i := 0 } lt(i, 64) { i := add(i, 1) } {
                mstore(add(dst, mul(i, 32)),
                    0x0000100100001002000010030000100400001005000010060000100700001008)
            }
        }
        uint256 g0 = gasleft();
        _nttInvPacked(B);
        g = g0 - gasleft();
    }

    // Cost of _vecMulModPacked alone (1 staticcall to MUL precompile)
    function gasVecMulModPacked() external view returns (uint256 g) {
        uint256 B;
        assembly ("memory-safe") {
            B := mload(0x40)
            mstore(0x40, add(B, 16384))
            // Fill A and B operand regions
            let dst := add(B, 2144)
            for { let i := 0 } lt(i, 128) { i := add(i, 1) } {
                mstore(add(dst, mul(i, 32)),
                    0x0000100100001002000010030000100400001005000010060000100700001008)
            }
        }
        uint256 g0 = gasleft();
        _vecMulModPacked(B);
        g = g0 - gasleft();
    }

    // Cost of the full HALFMUL pipeline kernel (2 NTTs + vecmul + mcopy + 2 unpack)
    // Excludes input decoding and output encoding.
    function gasHalfMulKernel(uint256[] memory s2, uint256[] memory ntth)
        external view returns (uint256 g)
    {
        uint256 B;
        assembly ("memory-safe") {
            B := mload(0x40)
            mstore(0x40, add(B, 16384))
        }
        uint256 g0 = gasleft();
        _unpackCompactToU32(s2, B + 2144);
        _nttFwdPacked(B);
        _unpackCompactToU32(ntth, B + 4192);
        _vecMulModPacked(B);
        assembly ("memory-safe") { mcopy(add(B, 2144), add(B, 8288), 2048) }
        _nttInvPacked(B);
        g = g0 - gasleft();
    }

    // Cost of the packed-input HALFMUL pipeline (skips the 2 unpack + 1 pack
    // steps that halfMul pays). Pure precompile + buffer cost.
    function gasHalfMulPackedKernel(bytes memory s2Packed, bytes memory ntthPacked)
        external view returns (uint256 g)
    {
        uint256 B;
        assembly ("memory-safe") {
            B := mload(0x40)
            mstore(0x40, add(B, 16384))
        }
        uint256 g0 = gasleft();
        assembly ("memory-safe") { mcopy(add(B, 2144), add(s2Packed, 32), 2048) }
        _nttFwdPacked(B);
        // the forward NTT uses B+4192.. as scratch: load the key after it
        assembly ("memory-safe") { mcopy(add(B, 4192), add(ntthPacked, 32), 2048) }
        _vecMulModPacked(B);
        assembly ("memory-safe") { mcopy(add(B, 2144), add(B, 8288), 2048) }
        _nttInvPacked(B);
        g = g0 - gasleft();
    }

    // Cost of hashToPoint (expanded writer, used by verify).
    function gasHashToPoint(bytes memory salt, bytes memory msgHash)
        external view returns (uint256 g)
    {
        uint256 dst;
        assembly ("memory-safe") {
            dst := mload(0x40)
            mstore(0x40, add(dst, 16384))   // 512 × uint256 expanded
        }
        uint256 g0 = gasleft();
        _hashToPointNIST_inline(salt, msgHash, dst);
        g = g0 - gasleft();
    }

    // Cost of the compact variant (writes 1024 bytes, 16 coeffs per word).
    function gasHashToPointCompact(bytes memory salt, bytes memory msgHash)
        external view returns (uint256 g)
    {
        uint256 dst;
        assembly ("memory-safe") {
            dst := mload(0x40)
            mstore(0x40, add(dst, 1024))    // 32 × uint256 compact
        }
        uint256 g0 = gasleft();
        _hashToPointNIST_compact(salt, msgHash, dst);
        g = g0 - gasleft();
    }

    // L2-norm check matching falcon_normalize, variant reading `hashed` from
    // an expanded uint256[](512) region (used internally by `verify`, where
    // hashToPoint writes in expanded form).
    function _normalizeExpanded(uint256 s1Packed, uint256[] memory s2, uint256 hashedOff)
        internal pure returns (bool result)
    {
        assembly ("memory-safe") {
            let norm := 0

            // Pass 1: hashed[i] - s1[i] (mod Q), centered, squared.
            for { let i := 0 } lt(i, 512) { i := add(i, 1) } {
                let coeff := and(mload(add(s1Packed, sub(shl(2, i), 28))), 0xFFFFFFFF)
                let s1i := addmod(mload(add(hashedOff, shl(5, i))), sub(12289, coeff), 12289)
                let cond := gt(s1i, 6144)
                s1i := add(mul(cond, sub(12289, s1i)), mul(sub(1, cond), s1i))
                norm := add(norm, mul(s1i, s1i))
            }

            // Pass 2: expand s2 inline + accumulate centered squares.
            let s2Ptr := add(s2, 32)
            for { let w := 0 } lt(w, 32) { w := add(w, 1) } {
                let word := mload(add(s2Ptr, shl(5, w)))
                for { let j := 0 } lt(j, 16) { j := add(j, 1) } {
                    let coeff := and(shr(shl(4, j), word), 0xffff)
                    let cond := gt(coeff, 6144)
                    let centered := add(mul(cond, sub(12289, coeff)), mul(sub(1, cond), coeff))
                    norm := add(norm, mul(centered, centered))
                }
            }

            result := gt(34034726, norm)
        }
    }

    // L2-norm check, variant reading `hashed` from a compact uint256[32]
    // region (used by `verifyCore` when the caller passes hashed via calldata).
    function _normalizePackedAndS2(uint256 s1Packed, uint256[] memory s2, uint256 hashedCpct)
        internal pure returns (bool result)
    {
        assembly ("memory-safe") {
            let norm := 0
            let s1Base := s1Packed

            // Pass 1: 32 words × 16 coeffs, hashed compact + s1 packed uint32 BE
            for { let w := 0 } lt(w, 32) { w := add(w, 1) } {
                let hWord := mload(add(hashedCpct, shl(5, w)))
                let s1BaseW := add(s1Base, shl(6, w))
                for { let j := 0 } lt(j, 16) { j := add(j, 1) } {
                    let hCoeff := and(shr(shl(4, j), hWord), 0xffff)
                    let s1Coeff := and(
                        mload(add(s1BaseW, sub(shl(2, j), 28))),
                        0xFFFFFFFF
                    )
                    let diff := addmod(hCoeff, sub(12289, s1Coeff), 12289)
                    let cond := gt(diff, 6144)
                    diff := add(mul(cond, sub(12289, diff)), mul(sub(1, cond), diff))
                    norm := add(norm, mul(diff, diff))
                }
            }

            // Pass 2: s2 compact inline expand.
            let s2Ptr := add(s2, 32)
            for { let w := 0 } lt(w, 32) { w := add(w, 1) } {
                let word := mload(add(s2Ptr, shl(5, w)))
                for { let j := 0 } lt(j, 16) { j := add(j, 1) } {
                    let coeff := and(shr(shl(4, j), word), 0xffff)
                    let cond := gt(coeff, 6144)
                    let centered := add(mul(cond, sub(12289, coeff)), mul(sub(1, cond), coeff))
                    norm := add(norm, mul(centered, centered))
                }
            }

            result := gt(34034726, norm)
        }
    }

    // ─────────────────────────────────────────────────────────────────────
    // hashToPoint NIST variants — SHAKE-256 via precompile 0x21
    //
    // These replace the Keccak-CTR variants from ethfalcon. They produce
    // the NIST Falcon round-3 compliant output (matches ZKNOX_HashToPoint.sol's
    // hashToPointNIST from the falcon repo).
    //
    // Algorithm:
    //   1. Build SHAKE input: [mode=256 | outLen=2048 | salt(40) | msg(32)]
    //   2. staticcall(0x21) → 2048 bytes of XOF stream
    //   3. Walk 16-bit BE chunks, accept < kq=61445, reduce mod q=12289
    //   4. Stop after 512 coefficients
    //
    // The 2048-byte initial squeeze covers > 99.999% of inputs without a
    // refill (Falcon's reject rate is ~6%, so 1024 attempts yield ~960
    // accepted on average — well above the 512 needed).
    // ─────────────────────────────────────────────────────────────────────

    // hashToPointNIST that writes 512 × uint256 directly into pre-allocated
    // memory at `dst` (expanded format, 16 KB). Used internally by `verify`
    // because there's no calldata cost on `hashed` (it stays in memory).
    function _hashToPointNIST_inline(bytes memory salt, bytes memory msgHash, uint256 dst)
        internal view
    {
        // Build SHAKE input header followed by salt || msgHash
        // [0..32]   mode = 256
        // [32..64]  outLen = 2048
        // [64..104] salt (40 bytes)
        // [104..136] msgHash (32 bytes)
        bytes memory shakeInput = abi.encodePacked(
            uint256(256), uint256(2048), salt, msgHash
        );

        // Staticcall the SHAKE-256 precompile and write 2048 bytes of XOF
        // into a scratch buffer, then walk it for rejection sampling.
        bytes memory xof = new bytes(2048);
        assembly ("memory-safe") {
            let inPtr  := add(shakeInput, 32)
            let inLen  := mload(shakeInput)
            let outPtr := add(xof, 32)
            // gas: leave plenty (precompile costs ~1100 gas)
            if iszero(staticcall(gas(), 0x21, inPtr, inLen, outPtr, 2048)) {
                revert(0, 0)
            }

            let i := 0
            let dstPtr := dst
            let byteIdx := 0
            for {} lt(i, 512) {} {
                if gt(add(byteIdx, 2), 2048) { break }
                // Load 32 bytes from xof at position byteIdx, keep top 2 bytes
                let chunk := shr(240, mload(add(outPtr, byteIdx)))
                byteIdx := add(byteIdx, 2)
                if lt(chunk, 61445) {
                    mstore(dstPtr, mod(chunk, 12289))
                    dstPtr := add(dstPtr, 32)
                    i := add(i, 1)
                }
            }

            // Refill path (extremely rare). We refill by re-squeezing larger
            // — same as the standalone ZKNOX_HashToPoint_NIST_NVMpy helper.
            if lt(i, 512) {
                // Re-squeeze 4096 bytes; the first 2048 are identical, so
                // we read past byteIdx in the new stream.
                mstore(add(shakeInput, 64), 4096) // overwrite outLen field
                let xof2 := mload(0x40)
                if iszero(staticcall(gas(), 0x21, inPtr, inLen, add(xof2, 32), 4096)) {
                    revert(0, 0)
                }
                mstore(xof2, 4096)
                mstore(0x40, add(xof2, add(32, 4096)))
                let xof2Ptr := add(xof2, 32)
                for {} lt(i, 512) {} {
                    if gt(add(byteIdx, 2), 4096) { break }
                    let chunk := shr(240, mload(add(xof2Ptr, byteIdx)))
                    byteIdx := add(byteIdx, 2)
                    if lt(chunk, 61445) {
                        mstore(dstPtr, mod(chunk, 12289))
                        dstPtr := add(dstPtr, 32)
                        i := add(i, 1)
                    }
                }
                if lt(i, 512) { revert(0, 0) }
            }
        }
    }

    // hashToPointNIST that writes the 512 coefficients into a *compact* buffer
    // (32 × uint256 = 1024 bytes) at offset `dst`. Same compact layout as
    // falcon's signature compact format (16 × uint16 LE per word).
    function _hashToPointNIST_compact(bytes memory salt, bytes memory msgHash, uint256 dst)
        internal view
    {
        bytes memory shakeInput = abi.encodePacked(
            uint256(256), uint256(2048), salt, msgHash
        );

        bytes memory xof = new bytes(2048);
        assembly ("memory-safe") {
            let inPtr  := add(shakeInput, 32)
            let inLen  := mload(shakeInput)
            let outPtr := add(xof, 32)
            if iszero(staticcall(gas(), 0x21, inPtr, inLen, outPtr, 2048)) {
                revert(0, 0)
            }

            let i := 0
            let wordAcc := 0
            let byteIdx := 0
            for {} lt(i, 512) {} {
                if gt(add(byteIdx, 2), 2048) { break }
                let chunk := shr(240, mload(add(outPtr, byteIdx)))
                byteIdx := add(byteIdx, 2)
                if lt(chunk, 61445) {
                    let slot := and(i, 15)
                    wordAcc := or(wordAcc, shl(shl(4, slot), mod(chunk, 12289)))
                    i := add(i, 1)
                    if eq(slot, 15) {
                        mstore(add(dst, shl(5, shr(4, sub(i, 1)))), wordAcc)
                        wordAcc := 0
                    }
                }
            }

            if lt(i, 512) {
                mstore(add(shakeInput, 64), 4096)
                let xof2 := mload(0x40)
                if iszero(staticcall(gas(), 0x21, inPtr, inLen, add(xof2, 32), 4096)) {
                    revert(0, 0)
                }
                mstore(xof2, 4096)
                mstore(0x40, add(xof2, add(32, 4096)))
                let xof2Ptr := add(xof2, 32)
                for {} lt(i, 512) {} {
                    if gt(add(byteIdx, 2), 4096) { break }
                    let chunk := shr(240, mload(add(xof2Ptr, byteIdx)))
                    byteIdx := add(byteIdx, 2)
                    if lt(chunk, 61445) {
                        let slot := and(i, 15)
                        wordAcc := or(wordAcc, shl(shl(4, slot), mod(chunk, 12289)))
                        i := add(i, 1)
                        if eq(slot, 15) {
                            mstore(add(dst, shl(5, shr(4, sub(i, 1)))), wordAcc)
                            wordAcc := 0
                        }
                    }
                }
                if lt(i, 512) { revert(0, 0) }
            }
        }
    }
}
