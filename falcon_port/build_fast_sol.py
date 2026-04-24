"""Build ZKNOX_ethfalcon_NVMpy_Fast.sol — fully inlined, packed-uint32 pipeline."""
import os, re

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

with open('/tmp/tw_fwd.hex') as f: TW_FWD = f.read().strip()
with open('/tmp/tw_inv.hex') as f: TW_INV = f.read().strip()

# Read body of _nttFwdPacked from the existing contract
with open(os.path.join(ROOT, 'solidity/src/ZKNOX_NTT_NVMpy_Fwd.sol')) as f:
    fwd_src = f.read()
# Extract the body of _nttFwdPacked
m = re.search(r'function _nttFwdPacked\(uint256 B\) internal view \{\s*bytes memory twRaw = TWIDDLES;\s*assembly \("memory-safe"\) \{(.+?)\n        \}\n    \}', fwd_src, re.DOTALL)
assert m, "could not extract _nttFwdPacked body"
fwd_body = m.group(1)

# Extract body of _nttInvPacked
with open(os.path.join(ROOT, 'solidity/src/ZKNOX_NTT_NVMpy_Inv.sol')) as f:
    inv_src = f.read()
m = re.search(r'function _nttInvPacked\(uint256 B\) internal view \{\s*bytes memory twRaw = INV_TWIDDLES;\s*assembly \("memory-safe"\) \{(.+?)\n        \}\n    \}', inv_src, re.DOTALL)
assert m, "could not extract _nttInvPacked body"
inv_body = m.group(1)

content = f'''// SPDX-License-Identifier: MIT
// Copyright (C) 2025-2026 - ZKNOX
pragma solidity ^0.8.25;

// ZKNOX_ethfalcon_NVMpy_Fast — fully inlined, packed-uint32 ethfalcon verifier.
//
// Performance optimizations vs ZKNOX_ethfalcon_NVMpy:
//   - All NTT logic inlined in this contract (no cross-contract calls).
//   - Coefficients live in a packed uint32 buffer (2 KB) throughout the
//     HALFMUL chain, instead of uint256[] (16 KB).
//   - VECMULMOD is a single MUL precompile call between two packed buffers.
//
// External ABI is identical to ZKNOX_ethfalcon_NVMpy.verify, so the same
// test vectors and benchmark harness apply directly.

contract ZKNOX_ethfalcon_NVMpy_Fast {{
    uint256 internal constant Q = 12289;
    uint256 internal constant N = 512;
    uint256 internal constant FALCON_QS1 = 6144;
    uint256 internal constant FALCON_SIG_BOUND = 34034726;
    uint256 internal constant FALCON_S256 = 32;

    bytes constant TWIDDLES_FWD = hex"{TW_FWD}";
    bytes constant TWIDDLES_INV = hex"{TW_INV}";

    // ───── Public verify entry point ─────
    function verify(
        bytes memory h,
        bytes memory salt,
        uint256[] memory s2,
        uint256[] memory ntth
    ) external view returns (bool) {{
        if (salt.length != 40) revert("invalid salt length");
        if (s2.length != FALCON_S256) revert("invalid s2 length");
        if (ntth.length != FALCON_S256) revert("invalid ntth length");

        uint256[] memory hashed = _hashToPointEVM(salt, h);

        // Allocate single 32 KB work buffer
        uint256 B;
        assembly ("memory-safe") {{
            B := mload(0x40)
            mstore(0x40, add(B, 32768))
        }}

        // s2_compact (uint256[32]) → packed uint32 at B+2144
        _unpackCompactToU32(s2, B + 2144);

        // NTT forward in-place at B+2144
        _nttFwdPacked(B);

        // ntth_compact → packed uint32 at B+4192
        _unpackCompactToU32(ntth, B + 4192);

        // VECMULMOD: [data | ntth] → output to scratch, then copy back to B+2144
        assembly ("memory-safe") {{
            mstore(add(B, 2048), 0x2a)    // op = '*'
            mstore(add(B, 2080), 12289)   // mod = Q
            mstore(add(B, 2112), 9)       // inBit = log2(N)
            if iszero(staticcall(gas(), 0x20, add(B, 2048), 4192, add(B, 8288), 2048)) {{
                revert(0, 0)
            }}
            mcopy(add(B, 2144), add(B, 8288), 2048)
        }}

        // NTT inverse in-place at B+2144
        _nttInvPacked(B);

        // Now packed uint32 result at B+2144 holds NTTINV(NTT(s2) × ntth) = s1 in expanded form.
        // _normalize directly from packed buffer.
        return _normalizePackedAndS2(B + 2144, s2, hashed);
    }}

    // ───── HALFMUL helpers ─────

    // Unpack a uint256[32] (16 × 16-bit coeffs per word) into a packed uint32
    // big-endian buffer of 512 entries (2048 bytes) at memory offset `dst`.
    function _unpackCompactToU32(uint256[] memory arr, uint256 dst) internal pure {{
        assembly ("memory-safe") {{
            let src := add(arr, 32)
            for {{ let w := 0 }} lt(w, 32) {{ w := add(w, 1) }} {{
                let word := mload(add(src, mul(w, 32)))
                let baseDst := add(dst, mul(w, 64))  // 16 coeffs × 4 bytes = 64 bytes per word
                // For each of 16 lanes: coeff i is at bit (i*16); we want it written as
                // a big-endian uint32 at byte offset (i*4) within this 64-byte block.
                // To write a uint32 big-endian, we do: mstore at (offset - 28), masking everything.
                // Simpler: build a uint256 holding 8 packed uint32s × 2 (two halves of 32 bytes each)
                // Actually let's just do it per-uint32 with mstore8 sequences? No, let's pack 8 lanes per mstore.

                // Build halfWord0 = coeffs 0..7 packed as 8 × uint32 big-endian (256 bits = 32 bytes)
                let h0 := shl(224, and(word, 0xffff))
                h0 := or(h0, shl(192, and(shr(16, word), 0xffff)))
                h0 := or(h0, shl(160, and(shr(32, word), 0xffff)))
                h0 := or(h0, shl(128, and(shr(48, word), 0xffff)))
                h0 := or(h0, shl(96,  and(shr(64, word), 0xffff)))
                h0 := or(h0, shl(64,  and(shr(80, word), 0xffff)))
                h0 := or(h0, shl(32,  and(shr(96, word), 0xffff)))
                h0 := or(h0,         and(shr(112, word), 0xffff))
                mstore(baseDst, h0)

                // Build halfWord1 = coeffs 8..15
                let h1 := shl(224, and(shr(128, word), 0xffff))
                h1 := or(h1, shl(192, and(shr(144, word), 0xffff)))
                h1 := or(h1, shl(160, and(shr(160, word), 0xffff)))
                h1 := or(h1, shl(128, and(shr(176, word), 0xffff)))
                h1 := or(h1, shl(96,  and(shr(192, word), 0xffff)))
                h1 := or(h1, shl(64,  and(shr(208, word), 0xffff)))
                h1 := or(h1, shl(32,  and(shr(224, word), 0xffff)))
                h1 := or(h1,         and(shr(240, word), 0xffff))
                mstore(add(baseDst, 32), h1)
            }}
        }}
    }}

    // ───── NTT forward (packed in-place at B+2144) ─────
    function _nttFwdPacked(uint256 B) internal view {{
        bytes memory twRaw = TWIDDLES_FWD;
        assembly ("memory-safe") {{{fwd_body}
        }}
    }}

    // ───── NTT inverse (packed in-place at B+2144) ─────
    function _nttInvPacked(uint256 B) internal view {{
        bytes memory twRaw = TWIDDLES_INV;
        assembly ("memory-safe") {{{inv_body}
        }}
    }}

    // ───── Normalize directly from packed uint32 buffer (s1 = polynomial product) ─────
    // Logic mirrors _nvmpy_falcon_normalize:
    //   1. norm = sum_i (centered(hashed[i] - s1[i]) mod Q)^2
    //   2. norm += sum_i (centered(s2_expanded[i]))^2
    //   3. return norm < FALCON_SIG_BOUND
    function _normalizePackedAndS2(uint256 s1Packed, uint256[] memory s2, uint256[] memory hashed)
        internal pure returns (bool result)
    {{
        assembly ("memory-safe") {{
            let norm := 0

            // Pass 1: hashed[i] - s1[i] (centered) squared
            // s1 is packed uint32 big-endian. To read coeff i:
            //   word = mload(s1Packed + (i / 8) * 32)
            //   coeff = (word >> ((7 - (i % 8)) * 32)) & 0xFFFFFFFF
            // But each coeff is 32 bits big-endian, so easier:
            //   byteOff = s1Packed + i * 4
            //   coeff = (mload(byteOff - 28)) & 0xFFFFFFFF
            // Use a 256-bit load and shift to extract via byte pos.
            let hashedPtr := add(hashed, 32)
            for {{ let i := 0 }} lt(i, 512) {{ i := add(i, 1) }} {{
                // Load 32-bit coeff at packed[i]
                let coeff := and(mload(add(s1Packed, sub(mul(i, 4), 28))), 0xFFFFFFFF)
                let s1i := addmod(mload(add(hashedPtr, mul(i, 32))), sub(12289, coeff), 12289)
                let cond := gt(s1i, 6144)  // FALCON_QS1
                s1i := add(mul(cond, sub(12289, s1i)), mul(sub(1, cond), s1i))
                norm := add(norm, mul(s1i, s1i))
            }}

            // Pass 2: expand s2 (compact) on the fly and add centered squares
            let s2Ptr := add(s2, 32)
            for {{ let w := 0 }} lt(w, 32) {{ w := add(w, 1) }} {{
                let word := mload(add(s2Ptr, mul(w, 32)))
                for {{ let j := 0 }} lt(j, 16) {{ j := add(j, 1) }} {{
                    let coeff := and(shr(mul(j, 16), word), 0xffff)
                    let cond := gt(coeff, 6144)
                    let centered := add(mul(cond, sub(12289, coeff)), mul(sub(1, cond), coeff))
                    norm := add(norm, mul(centered, centered))
                }}
            }}

            result := gt(34034726, norm)  // FALCON_SIG_BOUND
        }}
    }}

    // ───── Keccak-CTR hashToPointEVM (copy from ZKNOX_HashToPoint_NVMpy) ─────
    function _hashToPointEVM(bytes memory salt, bytes memory msgHash)
        internal pure returns (uint256[] memory output)
    {{
        output = new uint256[](512);
        bytes32 state = keccak256(abi.encodePacked(salt, msgHash));
        bytes memory extendedState = abi.encodePacked(state, uint64(0x00));
        assembly ("memory-safe") {{
            let counter := 0
            let i := 0
            let offset := add(output, 32)
            let extendedAdress := add(extendedState, 64)
            for {{}} lt(i, 512) {{}} {{
                let buffer := keccak256(add(extendedState, 32), 40)
                for {{ let j := 240 }} lt(j, 666) {{ j := sub(j, 16) }} {{
                    let chunk := and(shr(j, buffer), 0xffff)
                    if lt(chunk, 61445) {{
                        mstore(offset, mod(chunk, 12289))
                        offset := add(offset, 32)
                        i := add(i, 1)
                        if eq(i, 512) {{ break }}
                    }}
                }}
                counter := add(counter, 6277101735386680763835789423207666416102355444464034512896)
                mstore(extendedAdress, counter)
            }}
        }}
    }}
}}
'''

out = os.path.join(ROOT, 'solidity/src/ZKNOX_ethfalcon_NVMpy_Fast.sol')
with open(out, 'w') as f: f.write(content)
print(f"Wrote {out} ({len(content)} bytes)")
print(f"  Body sizes: fwd {len(fwd_body)} chars, inv {len(inv_body)} chars")
