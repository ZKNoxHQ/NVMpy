// Copyright (C) 2026 - ZKNOX
// SPDX-License-Identifier: MIT
// FILE: ZKNOX_packed_helpers.sol
// Description: Helpers for converting between uint256[](256) and packed uint32 BE bytes(1024).

pragma solidity ^0.8.25;

/// @notice Pack uint256[256] to bytes(1024). Each uint256 is masked to 32 bits.
/// @dev 8 coefficients packed per 32-byte word (big-endian, top bits first).
function packU32BE(uint256[] memory a) pure returns (bytes memory b) {
    require(a.length == 256, "pack: length != 256");
    b = new bytes(1024);
    assembly ("memory-safe") {
        let aPtr := add(a, 32)
        let dst := add(b, 32)
        for { let i := 0 } lt(i, 32) { i := add(i, 1) } {
            let baseA := add(aPtr, mul(i, 256))
            let baseD := add(dst, mul(i, 32))
            let w := shl(224, and(mload(baseA),                   0xFFFFFFFF))
            w := or(w, shl(192, and(mload(add(baseA, 32)),  0xFFFFFFFF)))
            w := or(w, shl(160, and(mload(add(baseA, 64)),  0xFFFFFFFF)))
            w := or(w, shl(128, and(mload(add(baseA, 96)),  0xFFFFFFFF)))
            w := or(w, shl(96,  and(mload(add(baseA, 128)), 0xFFFFFFFF)))
            w := or(w, shl(64,  and(mload(add(baseA, 160)), 0xFFFFFFFF)))
            w := or(w, shl(32,  and(mload(add(baseA, 192)), 0xFFFFFFFF)))
            w := or(w,         and(mload(add(baseA, 224)), 0xFFFFFFFF))
            mstore(baseD, w)
        }
    }
}

/// @notice Unpack bytes(1024) packed uint32 BE → uint256[256].
function unpackU32BE(bytes memory b) pure returns (uint256[] memory a) {
    require(b.length == 1024, "unpack: length != 1024");
    a = new uint256[](256);
    assembly ("memory-safe") {
        let src := add(b, 32)
        let dst := add(a, 32)
        for { let i := 0 } lt(i, 32) { i := add(i, 1) } {
            let w := mload(add(src, mul(i, 32)))
            let baseD := add(dst, mul(i, 256))
            mstore(baseD,            and(shr(224, w), 0xFFFFFFFF))
            mstore(add(baseD, 32),   and(shr(192, w), 0xFFFFFFFF))
            mstore(add(baseD, 64),   and(shr(160, w), 0xFFFFFFFF))
            mstore(add(baseD, 96),   and(shr(128, w), 0xFFFFFFFF))
            mstore(add(baseD, 128),  and(shr(96,  w), 0xFFFFFFFF))
            mstore(add(baseD, 160),  and(shr(64,  w), 0xFFFFFFFF))
            mstore(add(baseD, 192),  and(shr(32,  w), 0xFFFFFFFF))
            mstore(add(baseD, 224),  and(       w,  0xFFFFFFFF))
        }
    }
}

/// @notice Pointwise modular MUL on packed uint32 BE buffers (N=256) via precompile 0x20.
/// @dev Header: [op='*'(0x2A) | mod | inIndexBit=8], input = 96 + 1024 + 1024 = 2144 bytes.
function vecMulModPacked(bytes memory a, bytes memory b, uint256 q) view returns (bytes memory r) {
    require(a.length == 1024 && b.length == 1024, "vecMulMod: bad len");
    r = new bytes(1024);
    bool ok;
    assembly ("memory-safe") {
        let buf := mload(0x40)
        mstore(0x40, add(buf, 2144))
        mstore(buf, 0x2a)                  // op = '*' = MUL
        mstore(add(buf, 32), q)            // mod
        mstore(add(buf, 64), 8)            // inIndexBit = log2(N) = log2(256) = 8
        // Copy a (1024 bytes) right after header
        mcopy(add(buf, 96),  add(a, 32), 1024)
        // Copy b right after a
        mcopy(add(buf, 1120), add(b, 32), 1024)
        // Call precompile
        ok := staticcall(gas(), 0x20, buf, 2144, add(r, 32), 1024)
    }
    require(ok, "vecMulMod precompile failed");
}

/// @notice Pointwise modular ADD on packed uint32 BE buffers (N=256) via precompile 0x20.
function vecAddModPacked(bytes memory a, bytes memory b, uint256 q) view returns (bytes memory r) {
    require(a.length == 1024 && b.length == 1024, "vecAddMod: bad len");
    r = new bytes(1024);
    bool ok;
    assembly ("memory-safe") {
        let buf := mload(0x40)
        mstore(0x40, add(buf, 2144))
        mstore(buf, 0x2b)                  // op = '+' = ADD
        mstore(add(buf, 32), q)
        mstore(add(buf, 64), 8)
        mcopy(add(buf, 96),  add(a, 32), 1024)
        mcopy(add(buf, 1120), add(b, 32), 1024)
        ok := staticcall(gas(), 0x20, buf, 2144, add(r, 32), 1024)
    }
    require(ok, "vecAddMod precompile failed");
}

/// @notice Pointwise modular SUB on packed uint32 BE buffers (N=256) via precompile 0x20.
function vecSubModPacked(bytes memory a, bytes memory b, uint256 q) view returns (bytes memory r) {
    require(a.length == 1024 && b.length == 1024, "vecSubMod: bad len");
    r = new bytes(1024);
    bool ok;
    assembly ("memory-safe") {
        let buf := mload(0x40)
        mstore(0x40, add(buf, 2144))
        mstore(buf, 0x2d)                  // op = '-' = SUB
        mstore(add(buf, 32), q)
        mstore(add(buf, 64), 8)
        mcopy(add(buf, 96),  add(a, 32), 1024)
        mcopy(add(buf, 1120), add(b, 32), 1024)
        ok := staticcall(gas(), 0x20, buf, 2144, add(r, 32), 1024)
    }
    require(ok, "vecSubMod precompile failed");
}
