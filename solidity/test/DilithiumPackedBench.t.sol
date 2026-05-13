// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import "../src/dilithium/DilithiumNTT_Packed.sol";
import "../src/dilithium/DilithiumNTT_Yul.sol";

/// @notice Gas bench for Dilithium NTT — both VECOP (precompile 0x20) and
///         pure-Yul baseline. Same gasleft() snapshot method as Falcon for
///         direct comparability. Emits events with the numbers; read them
///         with `forge test -vvvv`.
contract DilithiumBench {
    DilithiumNTT_Packed public immutable vecop;
    DilithiumNTT_Yul    public immutable yul;

    constructor() {
        vecop = new DilithiumNTT_Packed();
        yul   = new DilithiumNTT_Yul();
    }

    function readGas() external view returns (
        uint256 vecopFwd, uint256 vecopInv,
        uint256 yulFwd,   uint256 yulInv
    ) {
        vecopFwd = vecop.gasNttForward();
        vecopInv = vecop.gasNttInverse();
        yulFwd   = yul.gasNttForward();
        yulInv   = yul.gasNttInverse();
    }
}

contract DilithiumPackedBenchTest {
    DilithiumBench bench = new DilithiumBench();

    event DilithiumGas(
        uint256 vecopForward, uint256 vecopInverse, uint256 vecopRoundtrip,
        uint256 yulForward,   uint256 yulInverse,   uint256 yulRoundtrip,
        uint256 speedupForwardX1000,   // ratio yul/vecop × 1000
        uint256 speedupInverseX1000
    );

    /// @notice Read the inner gas meters and emit them as an event.
    ///         Run with `forge test -vvvv` to see the emitted event.
    function test_BenchPacked() external {
        (
            uint256 vF, uint256 vI,
            uint256 yF, uint256 yI
        ) = bench.readGas();

        uint256 speedupF = vF == 0 ? 0 : (yF * 1000) / vF;
        uint256 speedupI = vI == 0 ? 0 : (yI * 1000) / vI;

        emit DilithiumGas(vF, vI, vF + vI, yF, yI, yF + yI, speedupF, speedupI);

        // Plausibility checks (so the test actually proves we ran something)
        require(vF > 5_000 && vF < 100_000, "vecop forward gas out of range");
        require(vI > 5_000 && vI < 100_000, "vecop inverse gas out of range");
        require(yF > 50_000 && yF < 1_000_000, "yul forward gas out of range");
        require(yI > 50_000 && yI < 1_000_000, "yul inverse gas out of range");
    }
}
