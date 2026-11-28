// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import {console} from "forge-std/Test.sol";
import "./falcon8.t.sol";

/// @notice prints the input of falcon8.t.sol's test_gas_verify_8 (650,242 in the repo)
contract NVMpyDump512b is Falcon8Test {
    function test_dump512_repo_vector() public view {
        console.logBytes(abi.encode(message, _katSalt(), _katS2(), pkc));
    }
}
