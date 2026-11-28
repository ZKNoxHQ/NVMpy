// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import {console} from "forge-std/Test.sol";
import "./falcon_KAT_file.t.sol";
import "../src/ZKNOX_falcon8.sol";

/// @notice prints abi.encode(message, salt, compact s2, compact ntth) of the NIST
///         KAT vectors (input of tools/gasbench, which measures gas under py-evm)
contract NVMpyDump512 is FalconKATFileTest {
    function test_dump512() public {
        string[] memory vectors = splitByDoubleNewline(vm.readFile("test/falcon512-KAT.rsp"));
        uint256 n;
        for (uint256 i = 0; i < vectors.length && n < 100; i++) {
            if (bytes(vectors[i]).length == 0) continue;
            KATVector memory vec = parseKATVector(vectors[i]);
            if (vec.msg.length == 0 || vec.pk.length == 0 || vec.sm.length == 0) continue;
            (uint256[] memory kpub, uint256[] memory s2, bytes memory salt, bytes memory message) =
                decompress_KAT(vec.pk, vec.sm, vec.mlen);
            uint256[] memory ntth = _ZKNOX_NTT_Compact(_ZKNOX_NTTFW_vectorized(kpub));
            console.logBytes(abi.encode(message, salt, _ZKNOX_NTT_Compact(s2), ntth));
            n++;
        }
    }
}

contract NVMpyGas512Forge is FalconKATFileTest {
    /// gas of falcon8 on NIST KAT 0 under forge (harness cross-check)
    function test_forge_gas_kat0() public {
        string[] memory cmds = new string[](2);
        cmds[0] = "cat";
        cmds[1] = "test/f1600_zknox.hex";
        bytes memory runtime = vm.ffi(cmds);
        bytes memory initCode = abi.encodePacked(hex"61", uint16(runtime.length), hex"8061000b5f395ff3", runtime);
        address helper;
        assembly {
            helper := create(0, add(initCode, 32), mload(initCode))
        }
        ZKNOX_falcon8 f8 = new ZKNOX_falcon8(helper);
        string[] memory vectors = splitByDoubleNewline(vm.readFile("test/falcon512-KAT.rsp"));
        for (uint256 i = 0; i < vectors.length; i++) {
            KATVector memory vec = parseKATVector(vectors[i]);
            if (vec.msg.length == 0 || vec.pk.length == 0 || vec.sm.length == 0) continue;
            (uint256[] memory kpub, uint256[] memory s2, bytes memory salt, bytes memory message) =
                decompress_KAT(vec.pk, vec.sm, vec.mlen);
            uint256[] memory ntth = _ZKNOX_NTT_Compact(_ZKNOX_NTTFW_vectorized(kpub));
            uint256[] memory cs2 = _ZKNOX_NTT_Compact(s2);
            uint256 g = gasleft();
            bool ok = f8.verify(message, salt, cs2, ntth);
            console.log("forge falcon8 NIST KAT 0:", g - gasleft());
            require(ok);
            break;
        }
    }
}
