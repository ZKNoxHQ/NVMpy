// SPDX-License-Identifier: MIT
// Copyright (C) 2026 - ZKNOX
// Stripped-down version of ZKNOX_ethfalcon.sol from the falcon repo.
// Only the basic `verify(h, salt, s2, ntth)` function is kept (the SSTORE2-
// based variant and the ISigVerifier inheritance are removed).
// Used as the BASELINE for gas comparison against ZKNOX_ethfalcon_NVMpy.
pragma solidity ^0.8.25;

import "./ZKNOX_common.sol";
import "./ZKNOX_falcon_utils.sol";
import "./ZKNOX_falcon_core.sol";
import "./ZKNOX_HashToPoint.sol";

contract ZKNOX_ethfalcon_baseline {
    function verify(
        bytes memory h,
        bytes memory salt,
        uint256[] memory s2,
        uint256[] memory ntth
    )
        external
        pure
        returns (bool result)
    {
        if (salt.length != 40) revert("invalid salt length");
        if (s2.length != falcon_S256) revert("invalid s2 length");
        if (ntth.length != falcon_S256) revert("invalid ntth length");

        uint256[] memory hashed = hashToPointEVM(salt, h);
        result = falcon_core(s2, ntth, hashed);
        return result;
    }
}
