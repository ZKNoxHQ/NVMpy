// Copyright (C) 2026 - ZKNOX
// SPDX-License-Identifier: MIT
// FILE: ZKNOX_SampleInBall_NVMpy.sol
// Description: SampleInBall via NVMpy SHAKE precompile (0x21).
//              Drop-in replacement for sampleInBallNist from
//              ZKNOX_SampleInBall.sol (which uses pure-EVM SHAKE).
//
// The original uses streaming squeezes (1 byte at a time inside a rejection
// loop). The precompile is one-shot, so we pre-squeeze a generous buffer
// (256 bytes) which covers all but cryptographically negligible cases. If the
// buffer is exhausted (probability < 2^-60 for random inputs), we re-squeeze
// 1024 bytes deterministically (SHAKE is a XOF, prefix is identical).
//
// Author: ZKNOX
pragma solidity ^0.8.25;

import {shake256} from "./ZKNOX_shake_NVMpy.sol";

/// @notice Sample a sparse ternary polynomial c with tau nonzero entries from cTilde.
/// @dev FIPS 204 algorithm 23 (SampleInBall), using SHAKE-256 via precompile 0x21.
/// @param cTilde Challenge seed (32 bytes from sig.cTilde).
/// @param tau Number of nonzero entries (= 39 for ML-DSA-44).
/// @param q Modulus (= 8380417 for Dilithium).
function sampleInBallNistView(bytes memory cTilde, uint256 tau, uint256 q)
    view
    returns (uint256[] memory c)
{
    // Initial squeeze: 256 bytes. First 8 = signInt, rest feeds rejection loop.
    bytes memory xof = shake256(cTilde, 256);

    // signInt: first 8 bytes, little-endian
    uint256 signInt = 0;
    unchecked {
        for (uint256 i = 0; i < 8; i++) {
            signInt |= uint256(uint8(xof[i])) << (8 * i);
        }
    }

    c = new uint256[](256);
    uint256 cursor = 8;            // position in xof[]
    uint256 xofLen = xof.length;
    uint256 j;
    bool needRefill = false;

    unchecked {
        for (uint256 i = 256 - tau; i < 256; i++) {
            // Rejection sample: read bytes until j <= i.
            while (true) {
                if (cursor >= xofLen) {
                    needRefill = true;
                    break;
                }
                j = uint256(uint8(xof[cursor]));
                cursor++;
                if (j <= i) break;
            }
            if (needRefill) break;

            // Fisher-Yates style swap/placement.
            c[i] = c[j];
            if (signInt & 1 == 1) {
                c[j] = q - 1; // = -1 mod q
            } else {
                c[j] = 1;
            }
            signInt >>= 1;
        }

        // Refill path (extremely rare: probability < 2^-60 for honest inputs).
        if (needRefill) {
            xof = shake256(cTilde, 1024);
            xofLen = xof.length;
            // cursor already counts the bytes consumed in the first squeeze;
            // SHAKE is deterministic so bytes [0..256] are identical → keep cursor.

            // Resume the rejection loop where it stopped.
            // We need to find which (i, signInt) pair was in-flight.
            // Simpler: re-init c, signInt, and re-run from scratch.
            // (This adds ~5K gas in the rare failure case but keeps code simple.)
            for (uint256 m = 0; m < 256; m++) c[m] = 0;
            signInt = 0;
            for (uint256 i = 0; i < 8; i++) {
                signInt |= uint256(uint8(xof[i])) << (8 * i);
            }
            cursor = 8;
            for (uint256 i = 256 - tau; i < 256; i++) {
                while (true) {
                    require(cursor < xofLen, "sampleInBall: refill exhausted");
                    j = uint256(uint8(xof[cursor]));
                    cursor++;
                    if (j <= i) break;
                }
                c[i] = c[j];
                if (signInt & 1 == 1) {
                    c[j] = q - 1;
                } else {
                    c[j] = 1;
                }
                signInt >>= 1;
            }
        }
    }
}
