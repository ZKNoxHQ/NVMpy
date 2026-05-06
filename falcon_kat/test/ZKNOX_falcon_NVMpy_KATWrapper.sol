// SPDX-License-Identifier: MIT
// Copyright (C) 2025-2026 - ZKNOX
pragma solidity ^0.8.25;

import "../src/falcon_nist/ZKNOX_falcon_NVMpy.sol";
import "../src/baseline/ZKNOX_falcon_encodings.sol";  // decompress_KAT
import "../src/baseline/ZKNOX_NTT_falcon.sol";        // _ZKNOX_NTTFW_vectorized, _ZKNOX_NTT_Compact

// KAT test wrapper for ZKNOX_falcon_NVMpy.
//
// Takes the raw NIST KAT format: (pk, sm, mlen) where:
//   pk    = encoded public key (1-byte tag 0x09 + compressed)
//   sm    = signed message: [slen:2][nonce:40][message:mlen][sig:slen]
//   mlen  = message length
//
// Internally:
//   1. Decompress (pk, sm) → (kpub_expanded, s2_expanded, salt, message)
//   2. Compute NTT-domain compact pubkey: ntth = NTT_Compact(NTTFW(kpub))
//   3. Compute compact s2:                cs2  = NTT_Compact(s2)
//   4. Call falcon.verify(message, salt, cs2, ntth)
//
// This mirrors what `falconKATS.t.sol::test_fullkats_vector0` does, but
// targets ZKNOX_falcon_NVMpy (NIST-compliant, NVMpy-accelerated).
contract ZKNOX_falcon_NVMpy_KATWrapper {
    ZKNOX_falcon_NVMpy public immutable falcon;

    constructor(ZKNOX_falcon_NVMpy f) {
        falcon = f;
    }

    /// Verifies a NIST KAT vector. Returns true iff the signature is valid.
    function verifyKAT(bytes memory pk, bytes memory sm, uint256 mlen)
        external view returns (bool)
    {
        uint256[] memory kpub;
        uint256[] memory s2;
        bytes memory salt;
        bytes memory message;

        (kpub, s2, salt, message) = decompress_KAT(pk, sm, mlen);

        // Build NTT-domain compact pubkey + compact s2 (same as falconKATS.t.sol)
        uint256[] memory ntth = _ZKNOX_NTT_Compact(_ZKNOX_NTTFW_vectorized(kpub));
        uint256[] memory cs2  = _ZKNOX_NTT_Compact(s2);

        return falcon.verify(message, salt, cs2, ntth);
    }
}
