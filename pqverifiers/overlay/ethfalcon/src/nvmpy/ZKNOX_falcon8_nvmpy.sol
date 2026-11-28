// SPDX-License-Identifier: MIT
// Copyright (C) 2026 - ZKNOX
// License: This software is licensed under MIT License
// FILE: ZKNOX_falcon8_nvmpy.sol
// ZKNOX_falcon8 (ETHFALCON exp/pq-verifier-gas 012e080) with s1 = INTT(NTT(s2) o h)
// computed through VECOP (falconProduct8Vecop). Everything else is falcon8's:
// interface, Keccak-f[1600] helper bound by code hash, SHAKE256 absorption,
// sampler with the norm of h - s1 folded in, SWAR norm and range check of s2.
pragma solidity ^0.8.25;

import "../ZKNOX_common.sol";
import "../ZKNOX_falcon_utils.sol";
import {hashToPointNormS1} from "../ZKNOX_falcon_core8.sol";
import {_s2NormCompact} from "../ZKNOX_NTT_falcon_fused.sol";
import {falconProduct8Vecop} from "./ZKNOX_NTT_falcon8_vecop.sol";

/// @notice falcon_core8 with the VECOP product: accepts iff s2 is in range and
///         ||s2||^2 + ||h - s1||^2 <= sigBound
function falcon_core8_vecop(
    bytes memory salt,
    bytes memory msgHash,
    address helper,
    uint256[] memory s2,
    uint256[] memory ntth
) view returns (bool) {
    if (s2.length != 32 || ntth.length != 32) return false;
    (uint256 outOfRange, uint256 norm) = _s2NormCompact(s2);
    if (outOfRange != 0) return false;
    uint256[] memory s1 = falconProduct8Vecop(s2, ntth);
    norm += hashToPointNormS1(salt, msgHash, helper, s1);
    return norm <= sigBound;
}

contract ZKNOX_falcon8_nvmpy {
    /// @notice same helper as ZKNOX_falcon8 (test/f1600_zknox.hex)
    bytes32 internal constant F1600_CODEHASH = 0x661c9f13236c0174873874530946d802d0ac54373091f0bdea36ab2e3f409155;

    function F1600_CODEHASH_PUBLIC() external pure returns (bytes32) {
        return F1600_CODEHASH;
    }

    address public immutable f1600Helper;

    error BadHelper();

    constructor(address helper) {
        if (helper.codehash != F1600_CODEHASH) revert BadHelper();
        f1600Helper = helper;
    }

    function verify(bytes memory h, bytes memory salt, uint256[] memory s2, uint256[] memory ntth)
        external
        view
        returns (bool result)
    {
        if (f1600Helper.codehash != F1600_CODEHASH) revert BadHelper();
        if (salt.length != 40) revert("invalid salt length");
        if (s2.length != falcon_S256) revert("invalid s2 length");
        if (ntth.length != falcon_S256) revert("invalid ntth length");
        result = falcon_core8_vecop(salt, h, f1600Helper, s2, ntth);
    }
}
