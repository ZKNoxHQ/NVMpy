// SPDX-License-Identifier: MIT
// Copyright (C) 2025-2026 - ZKNOX
pragma solidity ^0.8.24;

/// @title DilithiumNTT_Fwd — Forward NTT (v2: OPT 1 + OPT 3, conservative header hoisting)
/// @dev Optimizations vs. v1:
///   OPT 1: data lives persistently at B+2144 — eliminates the 2048-byte per-layer mcopy.
///   OPT 3: at s=8 (first layer), STACK(K=2, block=256) is the identity permutation.
///          ADD/SUB outputs are written directly into the two halves of the data area;
///          no STACK call is issued.
/// @dev Header writes that land in regions overwritten by other precompile outputs
///      are kept INSIDE the loop, because they would otherwise be clobbered
///      (ADD/SUB modulus at B+6176 is in the REPEAT output region; STACK header at
///      B+8192..8288 is in the MUL products region). Only the MUL header at
///      B+2048..B+2144 is hoisted — that region is never written by any precompile.
/// @dev Memory layout (B = scratch base, 14720 bytes total):
///   B+2048..2144  MUL header (static, safe to hoist)
///   B+2144..4192  data (persistent — OPT 1)
///   B+4192..6240  twiddles (MUL B operand; REPEAT output)
///   B+6144..6240  ADD/SUB header (overlap last 96B of twiddles, rewritten every layer)
///   B+6240..8288  products (MUL output / ADD/SUB input)
///   B+8192..8288  STACK header (overlap last 96B of products, rewritten every layer)
///   B+8288..9312  sums  (ADD output; unused at s=8)
///   B+9312..10336 diffs (SUB output; unused at s=8)
///   B+10496..14688 REPEAT scratch
contract DilithiumNTT_Fwd {

    uint256 constant Q = 8380417;
    uint256 constant NELEMS = 256;

    bytes constant TWIDDLES = hex"0000000100495e02000000000000000000000000000000000000000000000000000000010039756700000001003965690000000000000000000000000000000000000001004f062b000000010053df7300000001004fe03300000001004f066b000000010076b1ae0000000100360dd5000000010028edb00000000100207fe40000000100397283000000010070894a000000010008819200000001006d3dc800000001004c7294000000010041e0b4000000010028a3d2000000010066528a00000001004a18a7000000010079403400000001000a52ee00000001006b7d8100000001004e9f1d00000001001a287700000001002571df00000001001649ee00000001007611bd0000000100492bb700000001002af697000000010022d8d5000000010036f72a000000010030911e000000010029d13f0000000100492673000000010050685f00000001002010a200000001003887f7000000010011b2c300000001000603a400000001000e2bed000000010010b72c00000001004a5f3500000001001f9d150000000100428cd400000001003177f4000000010020e6120000000100341c1d00000001001ad8730000000100736681000000010049553f00000001003952f6000000010062564a000000010065ad050000000100439a1c000000010053aa5f000000010030b6220000000100087f3800000001003b0e6d00000001002c83da00000001001c496e0000000100330e2b00000001001c5b7000000001002ee3f10000000100137eb9000000010057a93000000001003ac6ef00000001003fd54c00000001004eb2ea0000000100503ee100000001007bb17500000001002648b400000001001ef25600000001001d90a2000000010045a6d400000001002ae59b000000010052589c00000001006ef1f500000001003f728800000001001751020000000100075d5900000001001187ba000000010052aca90000000100773e9e00000001000296d800000001002592ec00000001004cff120000000100404ce800000001004aa58200000001001e54e600000001004f16c100000001001a7e79000000010003978f00000001004e4817000000010031b85900000001005884cc00000001001b482700000001005b63d000000001005d787a000000010035225e0000000100400c7e00000001006c09d100000001005bd53200000001006bc4d30000000100258ecb00000001002e534c0000000100097a6c00000001003b882000000001006d285c00000001002ca4f80000000100337caa000000010014b2a00000000100558536000000010028f186000000010055795d00000001004af6700000000100234a86000000010075e826000000010078de66000000010005528c00000001007adf5900000001000f6e1700000001005bf3da0000000100459b7e0000000100628b3400000001005dbecb00000001001a9e7b00000001000006d900000001006257c50000000100574b3c000000010069a8ef0000000100289838000000010064b5fe00000001007ef8f500000001002a4e780000000100120a2300000001000154a8000000010009b7ff0000000100435e870000000100437ff800000001005cd5b400000001004dc04e00000001004728af00000001007f735d00000001000c8d0d00000001000f66d500000001005a6d80000000010061ab980000000100185d960000000100437f310000000100468298000000010066296000000001004bd579000000010028de060000000100465d8d000000010049b0e3000000010009b43400000001007c0db300000001005a68b00000000100409ba9000000010064d3d5000000010021762a00000001006585910000000100246e39000000010048c39b00000001007bc75900000001004f58590000000100392db20000000100230923000000010012eb670000000100454df2000000010030c31c0000000100285424000000010013232e00000001007faf8000000001002dbfcb0000000100022a0b00000001007e832c000000010026587a00000001006b33750000000100095b7600000001006be1cc00000001005e061e000000010078e00d0000000100628c3700000001003da60400000001004ae53c00000001001f1d6800000001006330bb00000001007361b800000001005ea06c0000000100671ac70000000100201fc600000001005ba4ff000000010060d772000000010008f20100000001006de0240000000100080e6d000000010056038e000000010069568800000001001e6d3e00000001002603bd00000001006a9dfa000000010007c01700000001006dbfd4000000010074d0bd000000010063e1e3000000010051957300000001007ab60d00000001002867ba00000001002decd4000000010058018c00000001003f4cf500000001000b70090000000100427e2300000001003cbd370000000100273333000000010067395700000001001a4b5d000000010019692600000001001ef206000000010011c14e00000001004c76c800000001003cf42f00000001007fb19a00000001006af66c00000001002e166900000001003352d6000000010003476000000001000852600000000100741e7800000001002f631600000001006f0a11000000010007c0f10000000100776d0b00000001000d1ff0000000010034582400000001000223d4000000010068c55900000001005e888500000001002faa32000000010023fc6500000001005e6942000000010051e0ed000000010065adb300000001002ca5e6000000010079e1fe00000001007b4064000000010035e1dd0000000100433aac0000000100464ade00000001001cfe14000000010073f1ce000000010010170e000000010074b6d7";

    function _nttFwdPacked(uint256 B) internal view {
        bytes memory twRaw = TWIDDLES;
        assembly ("memory-safe") {
            let tw := add(twRaw, 32)

            // Static MUL header @ B+2048 (safe: this region is never written by any precompile)
            mstore(add(B, 2048), 0x2a)
            mstore(add(B, 2080), 8380417)
            mstore(add(B, 2112), 8)

            for { let layer := 0 } lt(layer, 8) { layer := add(layer, 1) } {
                let s := sub(7, layer)

                // 1. BUILD twiddles at B+4192 (overwrites B+4192..B+6240, including ADD/SUB modulus slot)
                {
                    let tw_off   := and(shr(shl(4, layer), 0x04200220012000a00060004000200000), 0xffff)
                    let tw_bytes := shl(5, and(shr(shl(3, layer), 0x2010080402010101), 0xff))
                    let rK       := and(shr(shl(4, layer), 0x01000080004000200010000800040002), 0xffff)

                    switch eq(s, 0)
                    case 1 {
                        mcopy(add(B, 3168), add(tw, tw_off), tw_bytes)
                    }
                    default {
                        mstore(add(B, 6240), 0x52)
                        mstore(add(B, 6272), rK)
                        mstore(add(B, 6304), 8)
                        mcopy(add(B, 6336), add(tw, tw_off), tw_bytes)
                        if iszero(staticcall(gas(), 0x20, add(B, 6240), 2144, add(B, 3168), 1024)) { revert(0,0) }
                    }
                }

                // 2. MUL: [data | twiddles] -> products  (OPT 1: data already at B+2144)
                if iszero(staticcall(gas(), 0x20, add(B, 2048), 2144, add(B, 4192), 1024)) { revert(0,0) }

                // 3. ADD/SUB header — ALL THREE FIELDS written here because REPEAT clobbered B+6176.
                mstore(add(B, 4096), 0x2b)
                mstore(add(B, 4128), 8380417)
                mstore(add(B, 4160), s)

                // 4+5. Butterfly and merge
                switch eq(s, 7)
                case 1 {
                    // OPT 3: at s=8, STACK(K=2, block=256) is identity.
                    //        Write ADD/SUB outputs directly into data's two halves.
                    // ADD -> data[0..255]   (sums occupy bytes B+2144..B+3168)
                    if iszero(staticcall(gas(), 0x20, add(B, 4096), 1120, add(B, 2144), 512)) { revert(0,0) }
                    mstore(add(B, 4096), 0x2d)
                    // SUB -> data[256..511] (diffs occupy bytes B+3168..B+4192)
                    if iszero(staticcall(gas(), 0x20, add(B, 4096), 1120, add(B, 2656), 512)) { revert(0,0) }
                }
                default {
                    // ADD -> sums
                    if iszero(staticcall(gas(), 0x20, add(B, 4096), 1120, add(B, 5216), 512)) { revert(0,0) }
                    mstore(add(B, 4096), 0x2d)
                    // SUB -> diffs
                    if iszero(staticcall(gas(), 0x20, add(B, 4096), 1120, add(B, 5728), 512)) { revert(0,0) }
                    // STACK header — ALL THREE FIELDS written here because MUL clobbered B+8192..B+8288.
                    mstore(add(B, 5120), 0x54)
                    mstore(add(B, 5152), or(2, shl(16, shl(s, 1))))
                    mstore(add(B, 5184), 8)
                    // [sums | diffs] -> data
                    if iszero(staticcall(gas(), 0x20, add(B, 5120), 2144, add(B, 2144), 1024)) { revert(0,0) }
                }
            }
        }
    }

    function nttForward(uint256[] memory a) external view returns (uint256[] memory result) {
        result = new uint256[](NELEMS);
        uint256 B;
        assembly { B := mload(0x40) mstore(0x40, add(B, 8384)) }
        _pack(a, B + 2144);
        _nttFwdPacked(B);
        _unpack(B + 2144, result);
    }

    /// @notice nttForwardPacked — same as nttForward but I/O is packed uint32 BE bytes.
    /// @dev Input/output: 1024 bytes each (256 × uint32 BE coefficients).
    /// Skips _pack/_unpack overhead. Used by Dilithium NIST verifier.
    function nttForwardPacked(bytes calldata input) external view returns (bytes memory result) {
        require(input.length == 1024, "nttForwardPacked: input must be 1024 bytes");
        result = new bytes(1024);
        uint256 B;
        assembly { B := mload(0x40) mstore(0x40, add(B, 8384)) }
        // Copy input bytes directly to B+2144 (data region)
        assembly {
            calldatacopy(add(B, 2144), input.offset, 1024)
        }
        _nttFwdPacked(B);
        // Copy result from B+2144 to result bytes
        assembly {
            mcopy(add(result, 32), add(B, 2144), 1024)
        }
    }

    function gasNttForward() external view returns (uint256 g) {
        uint256[] memory a = _testPoly();
        uint256 B;
        assembly { B := mload(0x40) mstore(0x40, add(B, 8384)) }
        _pack(a, B + 2144);
        uint256 g0 = gasleft();
        _nttFwdPacked(B);
        g = g0 - gasleft();
    }
    function nttForwardHash() external view returns (bytes32) {
        uint256[] memory r = this.nttForward(_testPoly());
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
