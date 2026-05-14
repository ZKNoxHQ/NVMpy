// SPDX-License-Identifier: MIT
// Copyright (C) 2025-2026 - ZKNOX
pragma solidity ^0.8.24;

/// @title DilithiumNTT_Inv — Inverse NTT (v2: OPT 1 + OPT 2 + OPT 3, conservative header hoisting)
/// @dev Optimizations vs. v1:
///   OPT 1: data lives persistently at B+2144 — eliminates the 2048-byte per-layer mcopy.
///   OPT 2: n^-1 scaling is fused into the s=8 twiddles.
///          Compact twiddles [1, 10810] become [12265, 10918] where
///          12265 * 10810 mod 8380417 = 10918. The post-loop REPEAT+MUL is removed.
///   OPT 3: at s=8 (last layer), STACK(K=2, block=256) is the identity permutation.
///          ADD/SUB outputs are written directly to the merged buffer position;
///          no STACK call is issued.
/// @dev Header writes that land in regions overwritten by other precompile outputs
///      are kept INSIDE the loop:
///        - STACK header at B+4096..B+4192 sits inside the persistent data region and
///          would clobber data[60..63] if hoisted before the loop.
///        - MUL header at B+6144..B+6240 sits in the SUB output region and is clobbered
///          by SUB every iteration.
///      Only the ADD/SUB modulus at B+2080 is hoisted — that region is never touched
///      by any precompile write.
/// @dev Memory layout (B = scratch base, 14720 bytes total):
///   B+2048..2144  ADD/SUB header (opFlag/inIdxBit rewritten per layer; modulus static)
///   B+2144..4192  data (persistent — OPT 1)
///   B+4096..4192  STACK header (overlap with tail of data; written AFTER ADD/SUB consumes data)
///   B+4192..5216  sums  (ADD output)  — unused at s=8
///   B+5216..6240  diffs (SUB output)  — unused at s=8
///   B+6144..6240  MUL header (overlap with tail of diffs; rewritten every layer)
///   B+6240..8288  merged (STACK output at s<8) or [sums|diffs] (at s=8)
///   B+8288..10336 inv_twiddles (REPEAT output)
///   B+10496..14688 REPEAT scratch
contract DilithiumNTT_Inv {

    uint256 constant Q = 8380417;
    uint256 constant NELEMS = 256;

    bytes constant INV_TWIDDLES = hex"00000001000b292a00000001006fc8f300000001000bee33000000010062e1ed000000010039952300000001003ca555000000010049fe240000000100049f9d000000010005fe030000000100533a1b00000001001a324e00000001002dff1400000001002176bf00000001005be39c00000001005035cf000000010021577c0000000100171aa800000001007dbc2d00000001004b87dd000000010072c01100000001000872f60000000100781f10000000010010d5f00000000100507ceb00000001000bc1890000000100778da100000001007c98a100000001004c8d2b000000010051c998000000010014e9950000000100002e67000000010042ebd2000000010033693900000001006e1eb3000000010060edfb00000001006676db00000001006594a4000000010018a6aa000000010058acce00000001004322ca00000001003d61de0000000100746ff8000000010040930c000000010027de75000000010051f32d000000010057784700000001000529f400000001002e4a8e00000001001bfe1e00000001000b0f44000000010012202d0000000100781fea0000000100154207000000010059dc4400000001006172c30000000100168979000000010029dc73000000010077d194000000010011ffdd000000010076ee0000000001001f088f0000000100243b0200000001005fc03b000000010018c53a0000000100213f9500000001000c7e4900000001001caf46000000010060c299000000010034fac500000001004239fd00000001001d53ca000000010006fff4000000010021d9e3000000010013fe35000000010076848b000000010014ac8c00000001005987870000000100015cd500000001007db5f60000000100522036000000010000308100000001006cbcd30000000100578bdd00000001004f1ce500000001003a920f00000001006cf49a00000001005cd6de000000010046b24f00000001003087a800000001000418a80000000100371c6600000001005b71c800000001001a5a7000000001005e69d700000001001b0c2c00000001003f44580000000100257751000000010003d24e0000000100762bcd0000000100362f1e000000010039827400000001005701fb0000000100340a88000000010019b6a10000000100395d6900000001003c60d0000000010067826b00000001001e34690000000100257281000000010070792c00000001007352f40000000100006ca4000000010038b7520000000100321fb30000000100230a4d00000001003c600900000001003c817a000000010076280200000001007e8b5900000001006dd5de0000000100559189000000010000e70c00000001001b2a0300000001005747c9000000010016371200000001002894c500000001001d883c00000001007fd9280000000100654186000000010022213600000001001d54cd00000001003a4483000000010023ec2700000001007071ea00000001000500a800000001007a8d75000000010007019b000000010009f7db00000001005c957b000000010034e99100000001002a66a4000000010056ee7b00000001002a5acb00000001006b2d6100000001004c63570000000100533b09000000010012b7a500000001004457e100000001007665950000000100518cb500000001005a51360000000100141b2e0000000100240acf000000010013d63000000001003fd38300000001004abda300000001002267870000000100247c3100000001006497da0000000100275b3500000001004e27a800000001003197ea00000001007c48720000000100656188000000010030c9400000000100618b1b0000000100353a7f00000001003f9319000000010032e0ef00000001005a4d1500000001007d4929000000010008a16300000001002d335800000001006e584700000001007882a80000000100688eff0000000100406d79000000010010ee0c00000001002d8765000000010054fa6600000001003a392d0000000100624f5f000000010060edab000000010059974d0000000100042e8c00000001002fa1200000000100312d170000000100400ab5000000010045191200000001002836d100000001006c6148000000010050fc10000000010063849100000001004cd1d600000001006396930000000100535c27000000010044d19400000001007760c900000001004f29df00000001002c35a200000001003c45e500000001001a32fc00000001001d89b70000000100468d0b0000000100368ac200000001000c7980000000010065078e00000001004bc3e400000001005ef9ef00000001004e680d00000001003d532d00000001006042ec00000001003580cc00000001006f28d5000000010071b414000000010079dc5d00000001006e2d3e000000010047580a00000001005fcf5f00000001002f77a2000000010036b98e0000000100560ec200000001004f4ee3000000010048e8d700000001005d072c000000010054e96a000000010036b44a000000010009ce44000000010069961300000001005a6e22000000010065b78a00000001003140e400000001001462800000000100758d130000000100069fcd000000010035c75a0000000100198d770000000100573c2f00000001003dff4d0000000100336d6d000000010012a2390000000100775e6f00000001000f56b70000000100466d7e00000001005f601d000000010056f251000000010049d22c0000000100092e53000000010030d99600000001002fffce00000001002c008e000000010030d9d60000000100467a980000000100466a9a00000000000000000000000000000000007f60210000b662000000000000000000000000000000000000000000000000";

    function _nttInvPacked(uint256 B) internal view {
        bytes memory twRaw = INV_TWIDDLES;
        assembly ("memory-safe") {
            let tw := add(twRaw, 32)

            // Static ADD/SUB modulus @ B+2080 (safe: this region is never written by any precompile)
            mstore(add(B, 2080), 8380417)

            for { let s := 0 } lt(s, 8) { s := add(s, 1) } {

                // ADD header (opFlag + inIdxBit; modulus already hoisted)
                mstore(add(B, 2048), 0x2b)
                mstore(add(B, 2112), s)

                switch eq(s, 7)
                case 1 {
                    // OPT 3: last layer, STACK(K=2, block=256) is identity.
                    //        Feed [sums|diffs] directly into the MUL A-operand location (B+6240..B+8288).
                    // ADD -> merged[0..1024]   (B+6240..B+7264)
                    if iszero(staticcall(gas(), 0x20, add(B, 2048), 1120, add(B, 4192), 512)) { revert(0,0) }
                    mstore(add(B, 2048), 0x2d)
                    // SUB -> merged[1024..2048] (B+7264..B+8288)
                    //   NOTE: SUB writes 1024 bytes ending at B+8288. The MUL header region
                    //   (B+6144..B+6240) sits BEFORE B+6240 and is NOT touched here. However,
                    //   at s<8 iterations SUB wrote to B+5216..B+6240, which DID clobber the
                    //   MUL header. So we always rewrite the MUL header below before the MUL call.
                    if iszero(staticcall(gas(), 0x20, add(B, 2048), 1120, add(B, 4704), 512)) { revert(0,0) }

                    // OPT 2: fused inv-twiddles at s=8.
                    //   Compact [1, 10810] × n^-1 (=12265) = [12265, 10918].
                    //   (12265 * 10810 mod 8380417 = 10918)
                    // REPEAT header + compact twiddles
                    mstore(add(B, 6240), 0x52)
                    mstore(add(B, 6272), 2)
                    mstore(add(B, 6304), 8)
                    mstore(add(B, 6336), 0x007f60210000b662000000000000000000000000000000000000000000000000)
                    if iszero(staticcall(gas(), 0x20, add(B, 6240), 2144, add(B, 5216), 1024)) { revert(0,0) }

                    // MUL header — rewrite all 3 fields (SUB at previous layers clobbered this region,
                    // AND this iteration we need it fresh regardless).
                    mstore(add(B, 4096), 0x2a)
                    mstore(add(B, 4128), 8380417)
                    mstore(add(B, 4160), 8)
                    // Final MUL: [merged | fused_inv_tw] -> new data (already n^-1-scaled)
                    if iszero(staticcall(gas(), 0x20, add(B, 4096), 2144, add(B, 2144), 1024)) { revert(0,0) }
                }
                default {
                    // 1. ADD: data -> sums   (OPT 1: data already at B+2144)
                    if iszero(staticcall(gas(), 0x20, add(B, 2048), 1120, add(B, 3168), 512)) { revert(0,0) }
                    // 2. SUB: data -> diffs
                    mstore(add(B, 2048), 0x2d)
                    if iszero(staticcall(gas(), 0x20, add(B, 2048), 1120, add(B, 3680), 512)) { revert(0,0) }

                    // 3. STACK: write full header (all 3 fields) then call.
                    //    STACK header at B+4096..B+4192 sits inside the persistent data region,
                    //    but at this point ADD and SUB have already read data; the subsequent MUL
                    //    will overwrite the region with new data.
                    mstore(add(B, 3072), 0x54)
                    mstore(add(B, 3104), or(2, shl(16, shl(s, 1))))
                    mstore(add(B, 3136), 8)
                    if iszero(staticcall(gas(), 0x20, add(B, 3072), 2144, add(B, 4192), 1024)) { revert(0,0) }

                    // 4. REPEAT: build inv_twiddles for layer s
                    {
                        let tw_off   := and(shr(shl(4, s), 0x080007e007c007800700060004000000), 0xffff)
                        let tw_bytes := shl(5, and(shr(shl(3, s), 0x0101010204081020), 0xff))
                        let rK       := and(shr(shl(4, s), 0x00020004000800100020004000800100), 0xffff)

                        switch eq(s, 0)
                        case 1 {
                            mcopy(add(B, 5216), add(tw, tw_off), tw_bytes)
                        }
                        default {
                            mstore(add(B, 6240), 0x52)
                            mstore(add(B, 6272), rK)
                            mstore(add(B, 6304), 8)
                            mcopy(add(B, 6336), add(tw, tw_off), tw_bytes)
                            if iszero(staticcall(gas(), 0x20, add(B, 6240), 2144, add(B, 5216), 1024)) { revert(0,0) }
                        }
                    }

                    // 5. MUL: rewrite header (SUB clobbered B+6144..B+6240 this iteration) then call.
                    mstore(add(B, 4096), 0x2a)
                    mstore(add(B, 4128), 8380417)
                    mstore(add(B, 4160), 8)
                    // MUL: [merged | inv_twiddles] -> new data
                    if iszero(staticcall(gas(), 0x20, add(B, 4096), 2144, add(B, 2144), 1024)) { revert(0,0) }
                }
            }
            // No post-loop scaling: n^-1 has been fused into the s=8 twiddles (OPT 2).
        }
    }

    function nttInverse(uint256[] memory a) external view returns (uint256[] memory result) {
        result = new uint256[](NELEMS);
        uint256 B;
        assembly { B := mload(0x40) mstore(0x40, add(B, 8384)) }
        _pack(a, B + 2144);
        _nttInvPacked(B);
        _unpack(B + 2144, result);
    }

    /// @notice nttInversePacked — same as nttInverse but I/O is packed uint32 BE bytes.
    /// @dev Input/output: 1024 bytes each (256 × uint32 BE coefficients).
    /// Skips _pack/_unpack overhead. Used by Dilithium NIST verifier.
    function nttInversePacked(bytes calldata input) external view returns (bytes memory result) {
        require(input.length == 1024, "nttInversePacked: input must be 1024 bytes");
        result = new bytes(1024);
        uint256 B;
        assembly { B := mload(0x40) mstore(0x40, add(B, 8384)) }
        // Copy input bytes directly to B+2144 (data region)
        assembly {
            calldatacopy(add(B, 2144), input.offset, 1024)
        }
        _nttInvPacked(B);
        // Copy result from B+2144 to result bytes
        assembly {
            mcopy(add(result, 32), add(B, 2144), 1024)
        }
    }

    function gasNttInverse() external view returns (uint256 g) {
        uint256[] memory a = _testPoly();
        uint256 B;
        assembly { B := mload(0x40) mstore(0x40, add(B, 8384)) }
        _pack(a, B + 2144);
        uint256 g0 = gasleft();
        _nttInvPacked(B);
        g = g0 - gasleft();
    }
    function nttInverseHash() external view returns (bytes32) {
        uint256[] memory r = this.nttInverse(_testPoly());
        return _hashPacked(r);
    }
    function _pack(uint256[] memory a, uint256 dst) internal pure {
        assembly {
            let src := add(a, 32)
            for { let i := 0 } lt(i, 32) { i := add(i, 1) } {
                let b := mul(i, 256)
                let w := shl(224, and(mload(add(src, b)), 0xffffffff))
                w := or(w, shl(192, and(mload(add(src, add(b,  32))), 0xffffffff)))
                w := or(w, shl(160, and(mload(add(src, add(b,  64))), 0xffffffff)))
                w := or(w, shl(128, and(mload(add(src, add(b,  96))), 0xffffffff)))
                w := or(w, shl( 96, and(mload(add(src, add(b, 128))), 0xffffffff)))
                w := or(w, shl( 64, and(mload(add(src, add(b, 160))), 0xffffffff)))
                w := or(w, shl( 32, and(mload(add(src, add(b, 192))), 0xffffffff)))
                w := or(w,          and(mload(add(src, add(b, 224))), 0xffffffff))
                mstore(add(dst, shl(5, i)), w)
            }
        }
    }
    function _unpack(uint256 src, uint256[] memory result) internal pure {
        assembly {
            let dst := add(result, 32)
            for { let i := 0 } lt(i, 32) { i := add(i, 1) } {
                let w := mload(add(src, shl(5, i)))
                let b := mul(i, 256)
                mstore(add(dst, b),              and(shr(224, w), 0xffffffff))
                mstore(add(dst, add(b,  32)),    and(shr(192, w), 0xffffffff))
                mstore(add(dst, add(b,  64)),    and(shr(160, w), 0xffffffff))
                mstore(add(dst, add(b,  96)),    and(shr(128, w), 0xffffffff))
                mstore(add(dst, add(b, 128)),    and(shr( 96, w), 0xffffffff))
                mstore(add(dst, add(b, 160)),    and(shr( 64, w), 0xffffffff))
                mstore(add(dst, add(b, 192)),    and(shr( 32, w), 0xffffffff))
                mstore(add(dst, add(b, 224)),    and(w, 0xffffffff))
            }
        }
    }
    function _testPoly() internal pure returns (uint256[] memory a) {
        a = new uint256[](NELEMS);
        for (uint256 i = 0; i < NELEMS; i++) a[i] = (i * 37 + 5) % Q;
    }
    function _hashPacked(uint256[] memory r) internal pure returns (bytes32 h) {
        assembly {
            let buf := mload(0x40)
            let src := add(r, 32)
            for { let i := 0 } lt(i, 32) { i := add(i, 1) } {
                let b := mul(i, 256)
                let w := shl(224, and(mload(add(src, b)), 0xffffffff))
                w := or(w, shl(192, and(mload(add(src, add(b,  32))), 0xffffffff)))
                w := or(w, shl(160, and(mload(add(src, add(b,  64))), 0xffffffff)))
                w := or(w, shl(128, and(mload(add(src, add(b,  96))), 0xffffffff)))
                w := or(w, shl( 96, and(mload(add(src, add(b, 128))), 0xffffffff)))
                w := or(w, shl( 64, and(mload(add(src, add(b, 160))), 0xffffffff)))
                w := or(w, shl( 32, and(mload(add(src, add(b, 192))), 0xffffffff)))
                w := or(w,          and(mload(add(src, add(b, 224))), 0xffffffff))
                mstore(add(buf, shl(5, i)), w)
            }
            h := keccak256(buf, 512)
        }
    }
}
