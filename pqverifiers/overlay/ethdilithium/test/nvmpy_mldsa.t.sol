// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import {Test, console} from "forge-std/Test.sol";
import {F1600Helper} from "./F1600Helper.sol";
import {VecopMock} from "./VecopMock.sol";
import {ZKNOX_dilithium} from "../src/ZKNOX_dilithium.sol";
import {ZKNOX_dilithium65} from "../src/ZKNOX_dilithium65.sol";
import {ZKNOX_dilithium87} from "../src/ZKNOX_dilithium87.sol";
import {ZKNOX_dilithium_nvmpy} from "../src/nvmpy/ZKNOX_dilithium_nvmpy.sol";
import {ZKNOX_dilithium65_nvmpy} from "../src/nvmpy/ZKNOX_dilithium65_nvmpy.sol";
import {ZKNOX_dilithium87_nvmpy} from "../src/nvmpy/ZKNOX_dilithium87_nvmpy.sol";

interface IV {
    function verify(bytes calldata pk, bytes calldata m, bytes calldata signature, bytes calldata ctx)
        external
        view
        returns (bool);
}

/// NVMpy ML-DSA verifiers (VECOP NTT) against the repo verifiers on the NIST KAT
/// (test/KAT/nvmpy/kat{44,65,87}_10.json: the first 10 counts of the files written by
/// nvmpy_vectors/gen_kat.py from
/// PQCsignKAT_Dilithium{2,3,5}.rsp, keys in the repo's calldata form).
/// VECOP (0x20) is the Yul mirror VecopMock: correctness only, the gas of the
/// NVMpy variants is measured on the py-evm harness with the VECOP gas table.
/// All 100 counts run on the py-evm harness (bench/bench_mldsa_all.py).
contract NVMpyMLDSATest is Test {
    address helper;

    function setUp() public {
        vm.etch(address(0x20), type(VecopMock).runtimeCode);
        helper = F1600Helper.deploy(vm);
    }

    function _run(string memory lvl, address repo, address nv) internal {
        string memory json = vm.readFile(string.concat("test/KAT/nvmpy/kat", lvl, "_10.json"));
        uint256 n = vm.parseJsonUint(json, ".count");
        for (uint256 i = 0; i < n; i++) {
            string memory p = string.concat(".vectors[", vm.toString(i), "].");
            bytes memory pk = vm.parseJsonBytes(json, string.concat(p, "key"));
            bytes memory m = vm.parseJsonBytes(json, string.concat(p, "msg"));
            bytes memory sig = vm.parseJsonBytes(json, string.concat(p, "sig"));
            assertTrue(IV(repo).verify(pk, m, sig, ""), "repo");
            assertTrue(IV(nv).verify(pk, m, sig, ""), "nvmpy");
            if (i < 3) {
                // z, hint and c~ corruptions: both verifiers reject
                uint256[3] memory at = [uint256(100), sig.length - 3, 5];
                for (uint256 j = 0; j < 3; j++) {
                    sig[at[j]] ^= 0x04;
                    assertFalse(IV(repo).verify(pk, m, sig, ""), "repo tampered");
                    assertFalse(IV(nv).verify(pk, m, sig, ""), "nvmpy tampered");
                    sig[at[j]] ^= 0x04;
                }
                m[0] ^= 0x01;
                assertFalse(IV(nv).verify(pk, m, sig, ""), "nvmpy message");
            }
        }
        console.log(string.concat("ML-DSA-", lvl, " NIST KAT, both verifiers accept:"), n);
    }

    function testKat44() public {
        _run("44", address(new ZKNOX_dilithium(helper)), address(new ZKNOX_dilithium_nvmpy(helper)));
    }

    function testKat65() public {
        _run("65", address(new ZKNOX_dilithium65(helper)), address(new ZKNOX_dilithium65_nvmpy(helper)));
    }

    function testKat87() public {
        _run("87", address(new ZKNOX_dilithium87(helper)), address(new ZKNOX_dilithium87_nvmpy(helper)));
    }
}
