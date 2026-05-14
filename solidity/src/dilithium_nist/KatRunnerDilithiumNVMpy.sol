// Copyright (C) 2026 - ZKNOX
// SPDX-License-Identifier: MIT
// FILE: KatRunnerDilithiumNVMpy.sol
// Description: Runner contract for the Dilithium NIST KAT test.
//
// Compared to v3: takes already-deployed addresses in its constructor, so
// the runner deploy is small (single contract creation ~5M gas vs ~25M
// for chained creates). Each precondition contract is deployed in its own
// tx → no block gas limit issue.
//
// Author: ZKNOX
pragma solidity ^0.8.25;

import {ZKNOX_dilithium_NVMpy} from "./ZKNOX_dilithium_NVMpy.sol";
import {SSTORE2} from "sstore2/SSTORE2.sol";

contract KatRunnerDilithiumNVMpy {
    ZKNOX_dilithium_NVMpy public immutable dilithium;
    address public pubKeyContract;
    bytes public sig;
    bytes public msgs;

    /// @param dilithiumAddr address of the already-deployed ZKNOX_dilithium_NVMpy verifier
    constructor(address dilithiumAddr) {
        dilithium = ZKNOX_dilithium_NVMpy(dilithiumAddr);
    }

    /// @notice Store the public key data via SSTORE2.
    /// @dev publicKeyData = abi.encode(abi.encode(aHat), tr, abi.encode(t1))
    function setPubKey(bytes calldata publicKeyData) external {
        pubKeyContract = SSTORE2.write(publicKeyData);
    }

    /// @notice Store the signature.
    function setSig(bytes calldata sigData) external {
        sig = sigData;
    }

    /// @notice Store the message bytes.
    function setMsg(bytes calldata msgData) external {
        msgs = msgData;
    }

    /// @notice Verify the stored KAT vector.
    function runVerify() external view returns (bool) {
        return dilithium.verify(abi.encodePacked(pubKeyContract), msgs, sig, "");
    }
}
