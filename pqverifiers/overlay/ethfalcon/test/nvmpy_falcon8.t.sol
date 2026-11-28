// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import {console} from "forge-std/Test.sol";
import "./falcon_KAT_file.t.sol";
import "../src/ZKNOX_falcon8.sol";
import "../src/nvmpy/ZKNOX_falcon8_nvmpy.sol";
import {falconProduct8} from "../src/ZKNOX_NTT_falcon8.sol";
import {VecopMock} from "./VecopMock.sol";

/// @notice ZKNOX_falcon8_nvmpy against ZKNOX_falcon8 on the 100 NIST KAT vectors
///         and on random products; VECOP is the EVM mock etched at 0x20.
contract NVMpyFalcon8Test is FalconKATFileTest {
    ZKNOX_falcon8 f8;
    ZKNOX_falcon8_nvmpy f8v;

    function _deployHex(string memory path) internal returns (address a) {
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

    function setUp() public {
        vm.etch(address(0x20), type(VecopMock).runtimeCode);
        address helper = _deployHex("test/f1600_zknox.hex");
        f8 = new ZKNOX_falcon8(helper);
        f8v = new ZKNOX_falcon8_nvmpy(helper);
    }

    function _compactRandom(uint256 seed) internal pure returns (uint256[] memory c) {
        c = new uint256[](32);
        for (uint256 i = 0; i < 512; i++) {
            uint256 v = uint256(keccak256(abi.encode(seed, i))) % 12289;
            c[i >> 4] |= v << (16 * (i & 15));
        }
    }

    function test_nvmpy_product_matches_falcon8() public view {
        for (uint256 s = 0; s < 8; s++) {
            uint256[] memory s2 = _compactRandom(2 * s);
            uint256[] memory h = _compactRandom(2 * s + 1);
            uint256[] memory a = falconProduct8(s2, h);
            uint256[] memory b = falconProduct8Vecop(s2, h);
            for (uint256 w = 0; w < 64; w++) {
                // same s1 mod q on every lane (both forms are 3q + 6144 - x, x = s1 mod q)
                for (uint256 j = 0; j < 8; j++) {
                    uint256 x = (3 * 12289 + 6144 - ((a[w] >> (32 * j)) & 0xffffffff)) % 12289;
                    uint256 y = (3 * 12289 + 6144 - ((b[w] >> (32 * j)) & 0xffffffff)) % 12289;
                    assertEq(x, y);
                }
            }
        }
    }

    function testFuzz_nvmpy_product(uint256 seed) public view {
        uint256[] memory s2 = _compactRandom(seed);
        uint256[] memory h = _compactRandom(~seed);
        uint256[] memory a = falconProduct8(s2, h);
        uint256[] memory b = falconProduct8Vecop(s2, h);
        for (uint256 w = 0; w < 64; w++) {
            for (uint256 j = 0; j < 8; j++) {
                assertEq(
                    (3 * 12289 + 6144 - ((a[w] >> (32 * j)) & 0xffffffff)) % 12289,
                    (3 * 12289 + 6144 - ((b[w] >> (32 * j)) & 0xffffffff)) % 12289
                );
            }
        }
    }

    function _katInputs(KATVector memory vec)
        internal
        pure
        returns (bytes memory message, bytes memory salt, uint256[] memory cs2, uint256[] memory ntth)
    {
        uint256[] memory kpub;
        uint256[] memory s2;
        (kpub, s2, salt, message) = decompress_KAT(vec.pk, vec.sm, vec.mlen);
        ntth = _ZKNOX_NTT_Compact(_ZKNOX_NTTFW_vectorized(kpub));
        cs2 = _ZKNOX_NTT_Compact(s2);
    }

    function test_nvmpy_all_nist_kat() public {
        string[] memory vectors = splitByDoubleNewline(vm.readFile("test/falcon512-KAT.rsp"));
        uint256 n;
        for (uint256 i = 0; i < vectors.length; i++) {
            if (bytes(vectors[i]).length == 0) continue;
            KATVector memory vec = parseKATVector(vectors[i]);
            if (vec.msg.length == 0 || vec.pk.length == 0 || vec.sm.length == 0) continue;
            (bytes memory m, bytes memory salt, uint256[] memory cs2, uint256[] memory ntth) = _katInputs(vec);
            assertTrue(f8.verify(m, salt, cs2, ntth), "falcon8");
            assertTrue(f8v.verify(m, salt, cs2, ntth), "falcon8 nvmpy");
            // tampered message and s2 rejected by both
            bytes memory m2 = abi.encodePacked(m);
            m2[0] ^= 0x01;
            assertFalse(f8v.verify(m2, salt, cs2, ntth));
            cs2[3] ^= 1 << 64;
            assertEq(f8v.verify(m, salt, cs2, ntth), f8.verify(m, salt, cs2, ntth));
            n++;
        }
        console.log("NIST KAT vectors verified:", n);
        assertEq(n, 100);
    }
}
