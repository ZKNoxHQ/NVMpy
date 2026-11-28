// SPDX-License-Identifier: MIT
// Copyright (C) 2026 - ZKNOX
// License: This software is licensed under MIT License
// FILE: ZKNOX_falcon1024_nvmpy.sol
// ZKNOX_falcon1024 (ETHFALCON exp/falcon1024 189c486) with s1 = INTT(NTT(s2) o h) computed
// through VECOP (falconProduct1024Vecop). Everything else is falcon1024's: interface,
// Keccak-f[1600] helper bound by code hash, SHAKE256 absorption, eight-candidate sampler
// with the norm of h - s1 folded in, SWAR norm and range check of s2. The NTT tables live
// in a data contract (test/vecop_tables1024.hex, 24,561 bytes), bound by code hash too:
// with them the verifier would exceed EIP-170.
pragma solidity ^0.8.25;

import {hashToPointNormS1_1024, _s2NormCompact1024, falcon1024_S256, sigBound1024} from "../ZKNOX_falcon1024_core.sol";
import {falconProduct1024Vecop, _V1024_TB_CODEHASH} from "./ZKNOX_NTT_falcon1024_vecop.sol";

function falcon1024_norm_vecop(
    bytes memory salt,
    bytes memory msgHash,
    address helper,
    address tables,
    uint256[] memory s2,
    uint256[] memory ntth
) view returns (uint256 norm) {
    (uint256 outOfRange, uint256 n2) = _s2NormCompact1024(s2);
    if (outOfRange != 0) return type(uint256).max;
    uint256[] memory s1 = falconProduct1024Vecop(s2, ntth, tables);
    norm = n2 + hashToPointNormS1_1024(salt, msgHash, helper, s1);
}

contract ZKNOX_falcon1024_nvmpy {
    bytes32 internal constant F1600_CODEHASH = 0x661c9f13236c0174873874530946d802d0ac54373091f0bdea36ab2e3f409155;

    function F1600_CODEHASH_PUBLIC() external pure returns (bytes32) {
        return F1600_CODEHASH;
    }

    address public immutable f1600Helper;
    /// @notice the bound VECOP table contract
    address public immutable tables;

    error BadHelper();
    error BadTables();

    constructor(address helper, address tableContract) {
        if (helper.codehash != F1600_CODEHASH) revert BadHelper();
        if (tableContract.codehash != _V1024_TB_CODEHASH) revert BadTables();
        f1600Helper = helper;
        tables = tableContract;
    }

    function verify(bytes memory h, bytes memory salt, uint256[] memory s2, uint256[] memory ntth)
        external
        view
        returns (bool result)
    {
        if (f1600Helper.codehash != F1600_CODEHASH) revert BadHelper();
        if (salt.length != 40) revert("invalid salt length");
        if (s2.length != falcon1024_S256) revert("invalid s2 length");
        if (ntth.length != falcon1024_S256) revert("invalid ntth length");
        result = falcon1024_norm_vecop(salt, h, f1600Helper, tables, s2, ntth) <= sigBound1024;
    }
}
