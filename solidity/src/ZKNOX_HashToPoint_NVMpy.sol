// SPDX-License-Identifier: MIT
// Copyright (C) 2025-2026 - ZKNOX
pragma solidity ^0.8.25;

// ZKNOX_HashToPoint_NVMpy — Keccak-based hash-to-point for ETHFALCON
// Identical to hashToPointEVM() from ZKNOX_HashToPoint.sol. Included as a
// standalone file so the NVMpy port doesn't require linking to the
// original falcon repo source.

uint256 constant _HTP_N = 512;
uint256 constant _HTP_Q = 12289;
uint256 constant _HTP_KQ = 61445; // 5 * q

/// @notice Hash message to a polynomial using Keccak256-CTR (EVM-efficient XOF).
/// @param salt 40-byte salt
/// @param msgHash 32-byte message hash
/// @return output Array of 512 coefficients in Z_q
function hashToPointEVM_nvmpy(bytes memory salt, bytes memory msgHash)
    pure
    returns (uint256[] memory output)
{
    output = new uint256[](_HTP_N);

    bytes32 state = keccak256(abi.encodePacked(salt, msgHash));
    bytes memory extendedState = abi.encodePacked(state, uint64(0x00));

    assembly ("memory-safe") {
        let counter := 0
        let i := 0
        let offset := add(output, 32)
        let extendedAdress := add(extendedState, 64)
        for {} lt(i, _HTP_N) {} {
            let buffer := keccak256(add(extendedState, 32), 40)
            for { let j := 240 } lt(j, 666) { j := sub(j, 16) } {
                let chunk := and(shr(j, buffer), 0xffff)
                if lt(chunk, _HTP_KQ) {
                    mstore(offset, mod(chunk, _HTP_Q))
                    offset := add(offset, 32)
                    i := add(i, 1)
                    if eq(i, 512) { break }
                }
            }
            counter := add(counter, 6277101735386680763835789423207666416102355444464034512896)
            mstore(extendedAdress, counter)
        }
    }
}
