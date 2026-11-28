// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import {Test} from "forge-std/Test.sol";
import {VecopMock} from "./VecopMock.sol";
import {dilithiumCore1PackedCalldata, dilithiumCore2Calldata} from "../src/ZKNOX_dilithium_core_packed.sol";
import {dilithiumCore1PackedCalldata65, dilithiumCore2Calldata65} from "../src/ZKNOX_dilithium65_core_packed.sol";
import {dilithiumCore1PackedCalldata87, dilithiumCore2Calldata87} from "../src/ZKNOX_dilithium87_core_packed.sol";
import {sampleInBallFast, sampleInBallFastTau} from "../src/ZKNOX_shake_fast.sol";
import {
    dilithiumCore2Vecop, dilithiumCore2Vecop65, dilithiumCore2Vecop87
} from "../src/nvmpy/ZKNOX_NTT_dilithium_vecop.sol";
import {F1600Helper} from "./F1600Helper.sol";

/// w1 bytes of the NVMpy core2 (VECOP NTT, UseHint, w1Encode) against the repo core2, on the
/// z and c of a KAT signature with arbitrary hint masks (dense or sparse): the KAT hints have
/// at most omega = 80 / 55 / 75 set bits, these exercise every lane of the UseHint path.
contract Core2Pair {
    address immutable helper;

    constructor(address h) {
        helper = h;
    }

    function _masks(uint256 seed, uint256 i, uint256 sparse) internal pure returns (uint256 m) {
        m = uint256(keccak256(abi.encode(seed, i)));
        for (uint256 t = 0; t < sparse; t++) {
            m &= uint256(keccak256(abi.encode(seed, i, t)));
        }
    }

    function pair44(bytes calldata pk, bytes calldata sig, uint256 seed, uint256 sparse)
        external
        view
        returns (bytes memory a, bytes memory b)
    {
        (, uint256[][] memory z,) = dilithiumCore1PackedCalldata(sig);
        uint256[] memory c = sampleInBallFast(sig[0:32], helper);
        uint256[4] memory m;
        for (uint256 i = 0; i < 4; i++) {
            m[i] = _masks(seed, i, sparse);
        }
        a = dilithiumCore2Vecop(pk, z, c, m); // reads z and c only
        b = dilithiumCore2Calldata(pk, z, c, m); // uses them as scratch
    }

    function pair65(bytes calldata pk, bytes calldata sig, uint256 seed, uint256 sparse)
        external
        view
        returns (bytes memory a, bytes memory b)
    {
        (, uint256[][] memory z,) = dilithiumCore1PackedCalldata65(sig);
        uint256[] memory c = sampleInBallFastTau(sig[0:48], 49, helper);
        uint256[6] memory m;
        for (uint256 i = 0; i < 6; i++) {
            m[i] = _masks(seed, i, sparse);
        }
        a = dilithiumCore2Vecop65(pk, z, c, m);
        b = dilithiumCore2Calldata65(pk, z, c, m);
    }

    function pair87(bytes calldata pk, bytes calldata sig, uint256 seed, uint256 sparse)
        external
        view
        returns (bytes memory a, bytes memory b)
    {
        (, uint256[][] memory z,) = dilithiumCore1PackedCalldata87(sig);
        uint256[] memory c = sampleInBallFastTau(sig[0:64], 60, helper);
        uint256[8] memory m;
        for (uint256 i = 0; i < 8; i++) {
            m[i] = _masks(seed, i, sparse);
        }
        a = dilithiumCore2Vecop87(pk, z, c, m);
        b = dilithiumCore2Calldata87(pk, z, c, m);
    }
}

contract NVMpyCore2Test is Test {
    Core2Pair pair;
    string[3] json;

    function setUp() public {
        vm.etch(address(0x20), type(VecopMock).runtimeCode);
        pair = new Core2Pair(F1600Helper.deploy(vm));
        json[0] = vm.readFile("test/KAT/nvmpy/kat44_10.json");
        json[1] = vm.readFile("test/KAT/nvmpy/kat65_10.json");
        json[2] = vm.readFile("test/KAT/nvmpy/kat87_10.json");
    }

    function _vec(uint256 l, uint256 i) internal view returns (bytes memory pk, bytes memory sig) {
        string memory p = string.concat(".vectors[", vm.toString(i % 10), "].");
        pk = vm.parseJsonBytes(json[l], string.concat(p, "key"));
        sig = vm.parseJsonBytes(json[l], string.concat(p, "sig"));
    }

    /// forge-config: nvmpy.fuzz.runs = 24
    function testFuzz_core2_w1(uint256 seed) public view {
        uint256 sparse = seed % 4; // 1/2, 1/4, 1/8, 1/16 of the bits set
        (bytes memory pk, bytes memory sig) = _vec(0, seed >> 8);
        (bytes memory a, bytes memory b) = pair.pair44(pk, sig, seed, sparse);
        assertEq(a.length, 768);
        assertEq(a, b, "ML-DSA-44 w1");
        (pk, sig) = _vec(1, seed >> 16);
        (a, b) = pair.pair65(pk, sig, seed, sparse);
        assertEq(a.length, 768);
        assertEq(a, b, "ML-DSA-65 w1");
        (pk, sig) = _vec(2, seed >> 24);
        (a, b) = pair.pair87(pk, sig, seed, sparse);
        assertEq(a.length, 1024);
        assertEq(a, b, "ML-DSA-87 w1");
    }
}
