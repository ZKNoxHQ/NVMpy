// Copyright (C) 2026 - ZKNOX
// SPDX-License-Identifier: MIT
// FILE: KatRunnerDilithiumNVMpy.sol  — standard runner, single pubkey
pragma solidity ^0.8.25;

import {ZKNOX_dilithium_NVMpy} from "./ZKNOX_dilithium_NVMpy.sol";
import {SSTORE2} from "sstore2/SSTORE2.sol";

contract KatRunnerDilithiumNVMpy {
    ZKNOX_dilithium_NVMpy public immutable dilithium;
    address public pubKeyContract;
    bytes public sig;
    bytes public msgs;

    constructor(address dilithiumAddr) {
        dilithium = ZKNOX_dilithium_NVMpy(dilithiumAddr);
    }

    function setPubKey(bytes calldata publicKeyData) external {
        pubKeyContract = SSTORE2.write(publicKeyData);
    }

    function setSig(bytes calldata sigData) external { sig = sigData; }
    function setMsg(bytes calldata msgData) external { msgs = msgData; }

    function runVerify() external view returns (bool) {
        return dilithium.verify(abi.encodePacked(pubKeyContract), msgs, sig, "");
    }
}
