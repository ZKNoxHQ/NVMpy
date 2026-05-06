// SPDX-License-Identifier: MIT
// Copyright (C) 2025-2026 - ZKNOX
pragma solidity ^0.8.25;

import "../src/falcon_nist/ZKNOX_falcon_NVMpy.sol";

// Cross-check harness for the NVMpy-accelerated NIST-compliant falcon
// verifier. Same shape as the ethfalcon test contract.
contract ZKNOX_falcon_NVMpy_Test {
    ZKNOX_falcon_NVMpy public immutable falcon;

    constructor(ZKNOX_falcon_NVMpy f) {
        falcon = f;
    }

    function testVerify(
        bytes memory h,
        bytes memory salt,
        uint256[] memory s2,
        uint256[] memory ntth
    ) external view returns (bool) {
        bool ok = falcon.verify(h, salt, s2, ntth);
        require(ok, "verify returned false");
        return true;
    }

    function falconAddr() external view returns (address) {
        return address(falcon);
    }
}
