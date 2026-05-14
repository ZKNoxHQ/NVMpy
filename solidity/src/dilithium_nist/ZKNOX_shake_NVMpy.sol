// Copyright (C) 2026 - ZKNOX
// SPDX-License-Identifier: MIT
// FILE: ZKNOX_shake_NVMpy.sol
// SHAKE-256 wrappers using the NVMpy SHAKE precompile (0x21).
//
// Precompile 0x21 ABI:
//   [0..31]   mode = 256 (uint256 BE)         — SHAKE-256
//   [32..63]  outLen (uint256 BE)
//   [64..]    data (raw bytes)
//   Returns: outLen bytes of XOF stream
//
// One-shot model: absorb all input then squeeze outLen bytes.
// Semantically equivalent to: shakeUpdate(ctx, input); shakeDigest(ctx, outLen)
//
// Author: ZKNOX
pragma solidity ^0.8.25;

address constant SHAKE_PRECOMPILE = address(0x21);
uint256 constant SHAKE_256_MODE = 256;

/// @notice One-shot SHAKE-256 absorb+digest via precompile 0x21.
/// @dev Drop-in replacement for the (shakeUpdate, shakeDigest) sequence when
///      all input is available up-front. Returns `outLen` bytes of XOF stream.
function shake256(bytes memory input, uint256 outLen) view returns (bytes memory output) {
    bytes memory shakeInput = abi.encodePacked(
        uint256(SHAKE_256_MODE),
        uint256(outLen),
        input
    );
    (bool ok, bytes memory ret) = SHAKE_PRECOMPILE.staticcall(shakeInput);
    require(ok, "SHAKE precompile failed");
    require(ret.length == outLen, "SHAKE outLen mismatch");
    output = ret;
}

/// @notice Two-input variant — concat input1 || input2 then squeeze.
/// @dev Avoids one intermediate allocation when caller already has two parts.
function shake256(bytes memory input1, bytes memory input2, uint256 outLen)
    view
    returns (bytes memory output)
{
    bytes memory shakeInput = abi.encodePacked(
        uint256(SHAKE_256_MODE),
        uint256(outLen),
        input1,
        input2
    );
    (bool ok, bytes memory ret) = SHAKE_PRECOMPILE.staticcall(shakeInput);
    require(ok, "SHAKE precompile failed");
    require(ret.length == outLen, "SHAKE outLen mismatch");
    output = ret;
}
