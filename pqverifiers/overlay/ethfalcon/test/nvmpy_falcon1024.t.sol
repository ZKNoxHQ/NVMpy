// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import {Test, console} from "forge-std/Test.sol";
import "../src/ZKNOX_falcon1024.sol";
import {falconProduct1024} from "../src/ZKNOX_NTT_falcon1024.sol";
import "../src/nvmpy/ZKNOX_falcon1024_nvmpy.sol";
import {VecopMock} from "./VecopMock.sol";

/// @notice ZKNOX_falcon1024_nvmpy against ZKNOX_falcon1024 on the 100 NIST KAT vectors of
///         test/falcon1024_vectors.json and on random products (VECOP = EVM mock at 0x20)
contract NVMpyFalcon1024Test is Test {
    ZKNOX_falcon1024 falcon1024;
    ZKNOX_falcon1024_nvmpy f10v;
    address helper;
    address tables;
    string json;

    struct Vec {
        bytes msg;
        bytes salt;
        uint256[] s2;
        uint256[] ntth;
        uint256 norm;
    }

    function _deploy(string memory path) internal returns (address a) {
        string[] memory cmds = new string[](2);
        cmds[0] = "cat";
        cmds[1] = path;
        bytes memory runtime = vm.ffi(cmds);
        bytes memory initCode = abi.encodePacked(hex"61", uint16(runtime.length), hex"8061000b5f395ff3", runtime);
        assembly {
            a := create(0, add(initCode, 32), mload(initCode))
        }
        require(a != address(0), "CREATE failed");
    }

    function _vec(string memory kind, uint256 k) internal view returns (Vec memory v) {
        string memory p = string.concat(".", kind, "[", vm.toString(k), "]");
        v.msg = vm.parseJsonBytes(json, string.concat(p, ".msg"));
        v.salt = vm.parseJsonBytes(json, string.concat(p, ".salt"));
        v.s2 = vm.parseJsonUintArray(json, string.concat(p, ".s2"));
        v.ntth = vm.parseJsonUintArray(json, string.concat(p, ".ntth"));
        v.norm = vm.parseJsonUint(json, string.concat(p, ".norm"));
    }

    function setUp() public {
        vm.etch(address(0x20), type(VecopMock).runtimeCode);
        helper = _deploy("test/f1600_zknox.hex");
        tables = _deploy("test/vecop_tables1024.hex");
        falcon1024 = new ZKNOX_falcon1024(helper);
        f10v = new ZKNOX_falcon1024_nvmpy(helper, tables);
        json = vm.readFile("test/falcon1024_vectors.json");
    }

    function _rand(uint256 seed) internal pure returns (uint256[] memory c) {
        c = new uint256[](64);
        for (uint256 i = 0; i < 1024; i++) {
            c[i >> 4] |= (uint256(keccak256(abi.encode(seed, i))) % 12289) << (16 * (i & 15));
        }
    }

    function _same(uint256[] memory a, uint256[] memory b) internal pure {
        for (uint256 w = 0; w < 128; w++) {
            for (uint256 j = 0; j < 8; j++) {
                require(
                    (3 * 12289 + 6144 - ((a[w] >> (32 * j)) & 0xffffffff)) % 12289
                        == (3 * 12289 + 6144 - ((b[w] >> (32 * j)) & 0xffffffff)) % 12289,
                    "s1 mismatch"
                );
            }
        }
    }

    function test_nvmpy_product1024_matches() public view {
        for (uint256 s = 0; s < 4; s++) {
            uint256[] memory s2 = _rand(2 * s);
            uint256[] memory h = _rand(2 * s + 1);
            _same(falconProduct1024(s2, h), falconProduct1024Vecop(s2, h, tables));
        }
    }

    function testFuzz_nvmpy_product1024(uint256 seed) public view {
        _same(falconProduct1024(_rand(seed), _rand(~seed)), falconProduct1024Vecop(_rand(seed), _rand(~seed), tables));
    }

    function test_nvmpy1024_all_nist_kat() public view {
        for (uint256 k = 0; k < 100; k++) {
            Vec memory v = _vec("kat", k);
            assertEq(falcon1024_norm_vecop(v.salt, v.msg, helper, tables, v.s2, v.ntth), v.norm, "norm");
            assertTrue(f10v.verify(v.msg, v.salt, v.s2, v.ntth), vm.toString(k));
            assertTrue(falcon1024.verify(v.msg, v.salt, v.s2, v.ntth));
        }
    }

    function test_nvmpy1024_tampered() public view {
        Vec memory v = _vec("kat", 7);
        bytes memory m2 = abi.encodePacked(v.msg);
        m2[0] ^= 0x01;
        assertFalse(f10v.verify(m2, v.salt, v.s2, v.ntth));
        Vec memory w = _vec("kat", 8);
        assertFalse(f10v.verify(v.msg, v.salt, v.s2, w.ntth));
        v.s2[40] ^= 1 << 80;
        assertFalse(f10v.verify(v.msg, v.salt, v.s2, v.ntth));
    }

    function test_nvmpy1024_binding() public {
        vm.expectRevert(ZKNOX_falcon1024_nvmpy.BadTables.selector);
        new ZKNOX_falcon1024_nvmpy(helper, helper);
    }
}
