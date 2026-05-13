// SPDX-License-Identifier: MIT
// Copyright (C) 2025-2026 - ZKNOX
pragma solidity ^0.8.25;

import "../src/ethfalcon/ZKNOX_ethfalcon_NVMpy.sol";

// Cross-check harness for the NVMpy-accelerated ethfalcon verifier.
// Test vectors are passed via calldata (testVerify), so the test contract
// stays minimal and the harness shell script can re-use the same vectors
// with cast call.
contract ZKNOX_ethfalcon_NVMpy_Test {
    ZKNOX_ethfalcon_NVMpy public immutable falcon;

    constructor(ZKNOX_ethfalcon_NVMpy f) {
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

    function ethfalconAddr() external view returns (address) {
        return address(falcon);
    }
}
