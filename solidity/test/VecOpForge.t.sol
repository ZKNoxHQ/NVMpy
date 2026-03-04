// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../src/VecOpTest.sol";

/// @title VecOpForgeTest — Forge wrapper around VecOpTest
/// @notice Run with: forge test --fork-url http://127.0.0.1:8545 -vvv
contract VecOpForgeTest is Test {
    VecOpTest vecop;

    function setUp() public {
        vecop = new VecOpTest();
    }

    function test_BasicAdd() public view {
        assertTrue(vecop.testBasicAdd());
    }

    function test_MulMod() public view {
        assertTrue(vecop.testMulMod());
    }

    function test_SubMod() public view {
        assertTrue(vecop.testSubMod());
    }

    function test_Dot() public view {
        assertTrue(vecop.testDot());
    }

    function test_SubNoMod() public view {
        assertTrue(vecop.testSubNoMod());
    }

    function test_LargeN() public view {
        assertTrue(vecop.testLargeN());
    }

    function test_RunAll() public view {
        string memory result = vecop.runAll();
        assertEq(result, "ALL PASSED");
    }

    /// @notice Gas measurement: call each op at N=512 and log gas consumed
    function test_GasMeasurement() public {
        uint256 N = 512;
        uint32[] memory lanes = new uint32[](2 * N);
        for (uint256 i = 0; i < N; i++) {
            lanes[i]     = uint32((i * 1000 + 7) % 998244353);
            lanes[N + i] = uint32((i * 777  + 3) % 998244353);
        }

        // ADD nomod
        bytes memory addInput = vecop._buildInput(
            bytes32(uint256(uint8(0x2B))), 0, 9, 9, 0, lanes
        );
        uint256 g0 = gasleft();
        (bool ok1,) = address(0x20).staticcall(addInput);
        uint256 gasAdd = g0 - gasleft();
        assertTrue(ok1, "ADD failed");

        // MUL mod
        bytes memory mulInput = vecop._buildInput(
            bytes32(uint256(uint8(0x2A))), 998244353, 9, 9, 0, lanes
        );
        g0 = gasleft();
        (bool ok2,) = address(0x20).staticcall(mulInput);
        uint256 gasMul = g0 - gasleft();
        assertTrue(ok2, "MUL failed");

        // SUB mod
        bytes memory subInput = vecop._buildInput(
            bytes32(uint256(uint8(0x2D))), 998244353, 9, 9, 0, lanes
        );
        g0 = gasleft();
        (bool ok3,) = address(0x20).staticcall(subInput);
        uint256 gasSub = g0 - gasleft();
        assertTrue(ok3, "SUB failed");

        // DOT nomod
        bytes memory dotInput = vecop._buildInput(
            bytes32(uint256(uint88(bytes11("dot-product")))), 0, 9, 9, 0, lanes
        );
        g0 = gasleft();
        (bool ok4,) = address(0x20).staticcall(dotInput);
        uint256 gasDot = g0 - gasleft();
        assertTrue(ok4, "DOT failed");

        emit log_named_uint("Gas ADD nomod  @N=512", gasAdd);
        emit log_named_uint("Gas MUL mod    @N=512", gasMul);
        emit log_named_uint("Gas SUB mod    @N=512", gasSub);
        emit log_named_uint("Gas DOT nomod  @N=512", gasDot);
        emit log_named_uint("Gas formula 8+N=520  ", 520);
    }
}
