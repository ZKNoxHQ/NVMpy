// SPDX-License-Identifier: MIT
// Copyright (C) 2025-2026 - ZKNOX
pragma solidity ^0.8.24;

/// @title NTTFwd_GS — Forward NTT, Gentleman-Sande butterfly
///
/// GS approach: ADD/SUB FIRST, then MUL on diffs only.
/// Key optimization: SUB(outBit=9) produces contiguous diffs in side 0.
/// MUL operates on N=256 (diffs × twiddles) instead of N=512.
///
/// Per-layer flow (5 VECOP calls):
///   1. SUB(data, inBit=s, outBit=9, outSide=0)  → diffs contiguous (256 uint32)
///   2. Copy twiddles from constant               → 256 uint32 right after diffs
///   3. MUL([diffs|twiddles], N=256, inBit=8)     → products (256 uint32)
///   4. ADD(data, inBit=s, outBit=9, outSide=0)   → sums contiguous (256 uint32)
///   5. WHERE([sums|products], mask, N=256)        → merge → scatter back to data
///
/// Trade-off vs CT approach:
///   - MUL is N=256 instead of N=512           → saves ~256 gas/layer
///   - No REPEAT call (twiddles from constant) → saves ~562 gas/layer
///   - WHERE merge needs scatter (outBit≠inBit) or mstore loop
///   - Total: ~7K gas savings estimated
///
/// Memory layout (12768 bytes):
///   B+0:     header   (160)  ← shared for SUB, ADD (reuse same data position)
///   B+160:   data     (2048) ← polynomial, PRESERVED between SUB and ADD
///   B+2208:  data_pad (2048) ← B side of precompile input (zeros/don't care)
///   B+4256:  mul_hdr  (160)  ← MUL header
///   B+4416:  diffs    (1024) ← SUB output, contiguous (256 uint32)
///   B+5440:  twiddles (1024) ← from TWIDDLES constant (256 uint32)
///   B+6464:  whr_hdr  (160)  ← WHERE header
///   B+6624:  sums     (1024) ← ADD output, contiguous (256 uint32)
///   B+7648:  products (1024) ← MUL output, contiguous (256 uint32)
///   B+8672:  scratch  (4096) ← expansion for WHERE(N=512)

contract NTTFwd_GS {

    uint256 constant Q = 12289;
    uint256 constant NELEMS = 512;

    /// All twiddle pairs [1, ω] for 9 layers, word-aligned.
    /// Layout: layer 0 at offset 0 (K=2, 32 bytes), ..., layer 8 at offset 2080 (K=512, 2048 bytes)
    /// Twiddle count per layer = K = 2^(layer+1) uint32 values.
    /// For GS: we only need the HALF twiddles (ω values, not the 1s).
    /// Half = K/2 = 2^layer values per layer.
    bytes constant TWIDDLES = hex"00000001000005c70000000000000000000000000000000000000000000000000000000100002036000000010000141a00000000000000000000000000000000000000010000102600000001000019990000000100002d2f000000010000051900000001000016e40000000100000c7b00000001000004bc00000001000029930000000100000e25000000010000261000000001000022510000000100000dd60000000100001c8f0000000100002aba00000001000023010000000100001691000000010000139f000000010000193d000000010000166000000001000011ef0000000100000bbe0000000100002549000000010000023300000001000024620000000100000a410000000100002c4c00000001000012d50000000100000a4f0000000100002f75000000010000073d00000001000002d600000001000012030000000100002b68000000010000109f0000000100000ad000000001000006630000000100000b930000000100001ce1000000010000093e000000010000241600000001000023ee0000000100002fb00000000100002c190000000100001f21000000010000222000000001000012c50000000100002bdb00000001000008f6000000010000254600000001000012ee00000001000023c20000000100002181000000010000243b0000000100000c810000000100001c230000000100002ad3000000010000049200000001000026f200000001000003bb0000000100002ceb00000001000020940000000100002321000000010000095c00000001000011640000000100001b030000000100000b1500000001000000820000000100001eff0000000100002c480000000100000ea4000000010000197a0000000100002cc600000001000013cb000000010000276c0000000100002f8b00000001000026550000000100001f4b000000010000068900000001000014d30000000100001c840000000100002a9c00000001000026240000000100001051000000010000220100000001000001e000000001000024e700000001000003fe0000000100002ff8000000010000169f0000000100002de1000000010000265d0000000100002eae0000000100002f700000000100001a5b00000001000021cc0000000100000d830000000100000aab00000001000020a500000001000018ea0000000100001ce700000001000029220000000100000e7b0000000100002193000000010000143b0000000100000d360000000100000163000000010000108700000001000009f400000001000023580000000100002d280000000100000cd90000000100002824000000010000232d00000001000024c000000001000013e400000001000027d800000001000019860000000100001218000000010000112400000001000004ec000000010000014e000000010000097a000000010000059400000001000029610000000100000d48000000010000095f000000010000144700000001000023c1000000010000243900000001000000f30000000100000bb8000000010000029f0000000100000dcb0000000100002e250000000100000f910000000100001cd8000000010000277f00000001000029f90000000100001a4a0000000100002e5d00000001000023520000000100000a7e0000000100000b990000000100000f8a000000010000224b0000000100001b2d00000001000024d000000001000009420000000100002031000000010000273800000001000024bd0000000100002b800000000100000c72000000010000151f00000001000027b3000000010000065e0000000100000cc70000000100002028000000010000296800000001000022dd000000010000113e0000000100000b1f000000010000278300000001000011140000000100002525000000010000144b0000000100001ce20000000100002a3500000001000027000000000100001c4f0000000100000fd500000001000025ac0000000100002f900000000100001337000000010000087600000001000020b60000000100002f6100000001000023b40000000100001eac000000010000000300000001000005920000000100001dd30000000100002910000000010000067f00000001000021cd000000010000134a0000000100000a9000000001000014ab000000010000149d00000001000004900000000100002b4a0000000100002351000000010000085f0000000100002bd80000000100002e6d000000010000122500000001000010000000000100002e140000000100001544000000010000094d0000000100002a9f000000010000077800000001000010f10000000100002e4e000000010000137000000001000029ba0000000100002c96000000010000213d0000000100002c1700000001000013930000000100001f4500000001000013e0000000010000267c00000001000021c30000000100002456000000010000187b00000001000009760000000100001797000000010000088b0000000100000a060000000100002a61000000010000214e0000000100002407000000010000001b0000000100001c2500000001000006600000000100001cec00000001000003f9000000010000102f0000000100001d970000000100002f0f0000000100002a0000000001000021890000000100000a760000000100001c660000000100002de00000000100000ef90000000100000ec20000000100002e7b000000010000030500000001000013ed0000000100002bd600000001000026a000000001000001ba00000001000024a100000001000019bf00000001000001620000000100001d04000000010000139400000001000009b1000000010000041500000001000024d6000000010000283e000000010000295b00000001000022140000000100002d730000000100001bab000000010000159900000001000023820000000100002fc900000001000018080000000100001354000000010000019000000001000006c0000000010000191b00000001000017f80000000100001ada0000000100000e3b0000000100002ab2000000010000153b00000001000004e60000000100002c3400000001000028100000000100000f9e000000010000287f00000001000020da0000000100002e2d000000010000206d0000000100002e83000000010000013c0000000100001b26000000010000154600000001000017cd0000000100000e7e0000000100001e8e00000001000012b50000000100001d7400000001000015a10000000100000ecd000000010000009300000001000015500000000100001ea00000000100002be70000000100001e4900000001000015450000000100000f14000000010000258600000001000004a6000000010000211700000001000017e6000000010000172500000001000003fa0000000100002247000000010000041100000001000007b500000001000015c60000000100002b0300000001000009280000000100000feb00000001000014c300000001000010e4000000010000133400000001000027880000000100002df70000000100001c2a000000010000234300000001000018890000000100002c8c0000000100001c7000000001000007a40000000100002c160000000100000dcc0000000100002f100000000100002fc700000001000004510000000100002f730000000100001631000000010000226c00000001000022930000000100000b1c00000001000003cf000000010000107400000001000021ef00000001000017b400000001000001a500000001000020110000000100000e100000000100000cbf0000000100001df100000001000017bd00000001000012ae0000000100001903000000010000242c00000001000015da0000000100001f8c0000000100002e09000000010000025d0000000100002703000000010000155c00000001000003f2000000010000031300000001000022670000000100001479000000010000249900000001000023ca0000000100001fb800000001000013c10000000100001da70000000100000d750000000100001d5500000001000008010000000100001cd10000000100002ad800000001000000c000000001000001af00000001000029d600000001000009c900000001000017120000000100002f6a00000001000027b2000000010000208c00000001000024ea000000010000190f00000001000002a5000000010000185a0000000100000d080000000100002fcd000000010000239b000000010000052b0000000100000ace0000000100000c4e0000000100000527000000010000203300000001000002c50000000100001f71000000010000220f0000000100002cbe0000000100001850000000010000039a0000000100002e480000000100002012000000010000042200000001000007a60000000100001f1f00000001000027e30000000100002ba9000000010000004000000001000021b90000000100002d560000000100002666000000010000196b000000010000061e0000000100000b84000000010000263a00000001000018e20000000100001eb00000000100000efa0000000100001489000000010000292e00000001000023ce0000000100002413000000010000156e000000010000057c0000000100002ebc000000010000047a0000000100002c4d0000000100000e900000000100002030000000010000189b000000010000048700000001000017d3000000010000012700000001000016860000000100002d75000000010000214f0000000100000b67000000010000205100000001000020140000000100000d010000000100001f37000000010000257d00000001000000a800000001000029c700000001000007aa00000001000013f200000001000018b800000001000014b1000000010000181a0000000100000f7400000001000005500000000100002b510000000100001bc10000000100002606000000010000181700000001000024bf000000010000070d00000001000007a2000000010000080300000001000017fe000000010000098f0000000100000f7b0000000100002dc10000000100002297000000010000223800000001000024a500000001000000da00000001000026c800000001000028ce000000010000242b000000010000101300000001000014d5000000010000281200000001000016f400000001000008e9000000010000009c000000010000253200000001000020800000000100000f9700000001000001c500000001000018ed0000000100002e5f000000010000214500000001000012a60000000100001acc0000000100001281000000010000050d00000001000027f800000001000014f9000000010000237f0000000100001e74000000010000015e00000001000005e800000001000028ea0000000100001afa00000001000005d100000001000009c4000000010000062f00000001000018cb0000000100002b120000000100002fd000000001000018e600000001000005cb0000000100000bc1000000010000069d00000001000002d300000001000000ae0000000100000ab200000001000019150000000100000a5f000000010000199a000000010000284a0000000100000ead00000001000024940000000100002ea60000000100001d6f00000001000028bf00000001000001aa0000000100000cf3";

    /// Packed twiddle offsets, word counts, K values (same as NTTFwd_Reshape)
    uint256 constant FWD_OFFSETS = 0x082004200220012000a00060004000200000;
    uint256 constant FWD_WORDS   = 0x402010080402010101;
    uint256 constant FWD_KS      = 0x020001000080004000200010000800040002;

    function _nttFwdPacked(uint256 B) internal view {
        bytes memory twRaw = TWIDDLES;
        assembly ("memory-safe") {
            let tw := add(twRaw, 32)

            // Static modulus for arith ops
            mstore(add(B, 32), 12289)

            for { let layer := 0 } lt(layer, 9) { layer := add(layer, 1) } {
                let s := sub(8, layer)

                // ════════════════════════════════════════════════
                //  Step 1: SUB(data, inBit=s, outBit=9, outSide=0)
                //  → diffs contiguous at B+4416 (first 1024 bytes)
                // ════════════════════════════════════════════════
                mstore(B, 0x2d)           // SUB
                mstore(add(B, 64), s)     // inBit = s (butterfly gather)
                mstore(add(B, 96), 9)     // outBit = 9 (identity scatter)
                mstore(add(B, 128), 0)    // outSide = 0 → diffs in first half
                if iszero(staticcall(gas(), 0x20, B, 2208, add(B, 4416), 2048)) {
                    revert(0, 0)
                }
                // B+4416..B+5439 = diffs (256 uint32, contiguous)
                // B+5440..B+6463 = B_copy (256 uint32, will be overwritten)

                // ════════════════════════════════════════════════
                //  Step 2: Copy twiddles from constant to B+5440
                //  (overwrites B_copy from SUB output)
                //  Only need the half values (ω, not the [1,ω] pairs)
                // ════════════════════════════════════════════════
                let tw_off := and(shr(shl(4, layer), FWD_OFFSETS), 0xffff)
                let tw_words := and(shr(shl(3, layer), FWD_WORDS), 0xff)
                // The constant stores [1,ω] pairs. Extract just ω values:
                // For now, copy full pairs. MUL will multiply all, we need
                // diffs × ω at each position.
                //
                // Actually: REPEAT the twiddle pairs to 256 elements at B+5440,
                // then MUL will do diffs[j] * twiddle[j] for j=0..255.
                // The [1,ω] pattern means even positions get ×1, odd get ×ω.
                // That IS the butterfly: half the diffs ×1, half ×ω.
                //
                // REPEAT header at B+6464
                let rK := and(shr(shl(4, layer), FWD_KS), 0xffff)
                mstore(add(B, 6464), 0x52)    // REPEAT
                mstore(add(B, 6496), rK)      // K
                mstore(add(B, 6528), 9)       // inBit
                mstore(add(B, 6560), 9)       // outBit
                mstore(add(B, 6592), 0)       // outSide
                // Copy compact twiddles to REPEAT input area
                mcopy(add(B, 6624), add(tw, tw_off), shl(5, tw_words))
                // REPEAT → twiddles at B+5440 (overwrite B_copy)
                // Output only 1024 bytes (256 uint32, side 0)
                if iszero(staticcall(gas(), 0x20, add(B, 6464), 4256, add(B, 5440), 1024)) {
                    revert(0, 0)
                }
                // B+5440..B+6463 = twiddles (256 uint32, stretched)

                // ════════════════════════════════════════════════
                //  Step 3: MUL([diffs | twiddles], N=256)
                //  Header at B+4256, data at B+4416..B+6463 (2048 bytes)
                // ════════════════════════════════════════════════
                mstore(add(B, 4256), 0x2a)    // MUL
                mstore(add(B, 4288), 12289)   // modulus
                mstore(add(B, 4320), 8)       // inBit = 8 (identity for N=256)
                mstore(add(B, 4352), 8)       // outBit = 8
                mstore(add(B, 4384), 0)       // outSide = 0
                if iszero(staticcall(gas(), 0x20, add(B, 4256), 2208, add(B, 8672), 1024)) {
                    revert(0, 0)
                }
                // B+8672..B+9695 = products (256 uint32, contiguous)

                // ════════════════════════════════════════════════
                //  Step 4: ADD(data, inBit=s, outBit=9, outSide=0)
                //  → sums contiguous at B+6624 (first 1024 bytes)
                //  (data at B+160 is still intact!)
                // ════════════════════════════════════════════════
                mstore(B, 0x2b)           // ADD
                mstore(add(B, 64), s)     // inBit = s
                mstore(add(B, 96), 9)     // outBit = 9
                mstore(add(B, 128), 0)    // outSide = 0
                if iszero(staticcall(gas(), 0x20, B, 2208, add(B, 6624), 1024)) {
                    revert(0, 0)
                }
                // B+6624..B+7647 = sums (256 uint32, contiguous)

                // ════════════════════════════════════════════════
                //  Step 5: Merge [sums | products] → data
                //
                //  sums at B+6624 (256 uint32), products at B+8672 (256 uint32)
                //  NOT contiguous — need to build WHERE input.
                //
                //  Copy products after sums:
                // ════════════════════════════════════════════════
                mcopy(add(B, 7648), add(B, 8672), 1024)
                // B+6624..B+7647 = sums (256 uint32)
                // B+7648..B+8671 = products (256 uint32)
                // → contiguous [sums | products] at B+6624..B+8671 (2048 bytes)

                // WHERE header at B+6464: [WHERE, mask, 8, 8, 0]
                // N=256, identity inBit/outBit
                // mask: at position j (0..255), select sums (A) or products (B)
                // We need: output scattered by bit s
                // Since sums correspond to bit-s=0 side and products to bit-s=1 side,
                // and WHERE(N=256) produces 512 uint32 (2*256),
                // the output [C(256) | B_copy(256)] = 512 uint32 written to data.
                //
                // But C has the merged result only for N=256 positions.
                // We need to scatter back to 512 positions by bit s.
                //
                // Alternative: expand sums/products to 512 each, WHERE(N=512).
                // Expand sums:
                {
                    // Build [sums_expanded(512) | products_expanded(512)] at B+8672
                    // sums_expanded: 512 uint32 with sums at bit-s=0 positions, 0 elsewhere
                    // products_expanded: 512 uint32 with products at bit-s=1 positions, 0 elsewhere

                    // Zero out expansion buffer
                    for { let i := 0 } lt(i, 128) { i := add(i, 1) } {
                        mstore(add(add(B, 8832), shl(5, i)), 0)
                    }

                    // Scatter sums to bit-s=0 positions
                    let si := 0
                    for { let j := 0 } lt(j, 512) { j := add(j, 1) } {
                        if iszero(and(shr(s, j), 1)) {
                            // Load sum value (4 bytes at a time)
                            let off_src := add(add(B, 6624), mul(si, 4))
                            let off_dst := add(add(B, 8832), mul(j, 4))
                            // mstore writes 32 bytes; we need 4-byte writes
                            // Use mstore8 approach for uint32
                            let v := shr(224, mload(off_src))
                            mstore(off_dst, shl(224, v))
                            si := add(si, 1)
                        }
                    }

                    // Scatter products to bit-s=1 positions
                    let pi := 0
                    for { let j := 0 } lt(j, 512) { j := add(j, 1) } {
                        if and(shr(s, j), 1) {
                            let off_src := add(add(B, 7648), mul(pi, 4))
                            let off_dst := add(add(B, 8832), mul(j, 4))
                            let v := shr(224, mload(off_src))
                            mstore(off_dst, shl(224, v))
                            pi := add(pi, 1)
                        }
                    }

                    // Copy merged data back to B+160
                    mcopy(add(B, 160), add(B, 8832), 2048)
                }
            }
        }
    }

    // ═══ Public API ═══

    function nttForward(uint256[] memory a) external view returns (uint256[] memory result) {
        result = new uint256[](NELEMS);
        uint256 B;
        assembly { B := mload(0x40) mstore(0x40, add(B, 12768)) }
        _pack(a, B + 160);
        _nttFwdPacked(B);
        _unpack(B + 160, result);
    }

    function gasNttForward() external view returns (uint256 g) {
        uint256[] memory a = _testPoly();
        uint256 B;
        assembly { B := mload(0x40) mstore(0x40, add(B, 12768)) }
        _pack(a, B + 160);
        uint256 g0 = gasleft();
        _nttFwdPacked(B);
        g = g0 - gasleft();
    }

    function nttForwardHash() external view returns (bytes32 h) {
        uint256[] memory r = this.nttForward(_testPoly());
        assembly {
            let buf := mload(0x40)
            let src := add(r, 32)
            for { let i := 0 } lt(i, 64) { i := add(i, 1) } {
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
            h := keccak256(buf, 2048)
        }
    }

    function _pack(uint256[] memory a, uint256 dst) internal pure {
        assembly {
            let src := add(a, 32)
            for { let i := 0 } lt(i, 64) { i := add(i, 1) } {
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
            for { let i := 0 } lt(i, 64) { i := add(i, 1) } {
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
}
