// Copyright (C) 2026 - ZKNOX
// SPDX-License-Identifier: MIT
// FILE: BenchRunnerDilithiumNVMpy.sol
// Description: Bench runner that exposes individual component costs of the
//              NVMpy Dilithium verifier.
//
// Exposes:
//   - gasFullVerify()       : full verify pipeline gas
//   - gasNttFwd()           : 1 forward NTT via DilithiumNTT_Fwd contract
//   - gasNttInv()           : 1 inverse NTT via DilithiumNTT_Inv contract
//   - gasShake256_32()      : SHAKE-256 with outLen=32 (final hash size)
//   - gasShake256_64()      : SHAKE-256 with outLen=64 (mu hash size)
//   - gasShake256_256()     : SHAKE-256 with outLen=256 (sampleInBall buffer)
//   - gasSampleInBall()     : sampleInBallNistView (SHAKE + rejection loop)
//
// Uses the SAME setters as KatRunner (setPubKey, setSig, setMsg) so the data
// is already loaded after running test_dilithium_nist.sh.
//
// Author: ZKNOX
pragma solidity ^0.8.25;

import {ZKNOX_dilithium_NVMpy} from "./ZKNOX_dilithium_NVMpy.sol";
import {DilithiumNTT_Fwd} from "../dilithium/DilithiumNTT_Fwd.sol";
import {DilithiumNTT_Inv} from "../dilithium/DilithiumNTT_Inv.sol";
import {sampleInBallNistView} from "./ZKNOX_SampleInBall_NVMpy.sol";
import {shake256} from "./ZKNOX_shake_NVMpy.sol";
import {SSTORE2} from "sstore2/SSTORE2.sol";

contract BenchRunnerDilithiumNVMpy {
    ZKNOX_dilithium_NVMpy public immutable dilithium;
    DilithiumNTT_Fwd public immutable fwdContract;
    DilithiumNTT_Inv public immutable invContract;
    address public pubKeyContract;
    bytes public sig;
    bytes public msgs;

    constructor(address dilithiumAddr, address fwdAddr, address invAddr) {
        dilithium = ZKNOX_dilithium_NVMpy(dilithiumAddr);
        fwdContract = DilithiumNTT_Fwd(fwdAddr);
        invContract = DilithiumNTT_Inv(invAddr);
    }

    function setPubKey(bytes calldata publicKeyData) external {
        pubKeyContract = SSTORE2.write(publicKeyData);
    }

    function setSig(bytes calldata sigData) external { sig = sigData; }

    function setMsg(bytes calldata msgData) external { msgs = msgData; }

    /// @notice Full verify call — main reference point
    function gasFullVerify() external view returns (uint256 g) {
        uint256 g0 = gasleft();
        bool ok = dilithium.verify(abi.encodePacked(pubKeyContract), msgs, sig, "");
        g = g0 - gasleft();
        require(ok, "verify returned false");
    }

    /// @notice 1 forward NTT (uint256[256] in, uint256[256] out)
    function gasNttFwd() external view returns (uint256 g) {
        uint256[] memory a = _testPoly();
        uint256 g0 = gasleft();
        fwdContract.nttForward(a);
        g = g0 - gasleft();
    }

    /// @notice 1 inverse NTT
    function gasNttInv() external view returns (uint256 g) {
        uint256[] memory a = _testPoly();
        uint256 g0 = gasleft();
        invContract.nttInverse(a);
        g = g0 - gasleft();
    }

    /// @notice SHAKE-256 with outLen=32 (final hash)
    function gasShake256_32() external view returns (uint256 g) {
        bytes memory input = _shakeInput(64);
        uint256 g0 = gasleft();
        shake256(input, 32);
        g = g0 - gasleft();
    }

    /// @notice SHAKE-256 with outLen=64 (mu hash)
    function gasShake256_64() external view returns (uint256 g) {
        bytes memory input = _shakeInput(64 + msgs.length);
        uint256 g0 = gasleft();
        shake256(input, 64);
        g = g0 - gasleft();
    }

    /// @notice SHAKE-256 with outLen=256 (sampleInBall pre-squeeze)
    function gasShake256_256() external view returns (uint256 g) {
        bytes memory input = _shakeInput(32);
        uint256 g0 = gasleft();
        shake256(input, 256);
        g = g0 - gasleft();
    }

    /// @notice sampleInBallNistView: SHAKE-256 + rejection sampling loop
    function gasSampleInBall() external view returns (uint256 g) {
        bytes memory cTilde = _shakeInput(32);
        uint256 g0 = gasleft();
        sampleInBallNistView(cTilde, 39, 8380417);
        g = g0 - gasleft();
    }

    // ─── helpers ──────────────────────────────────────────────────────────

    function _testPoly() internal pure returns (uint256[] memory a) {
        a = new uint256[](256);
        unchecked {
            for (uint256 i = 0; i < 256; i++) {
                a[i] = (i * 0x9E3779B97F4A7C15) % 8380417;
            }
        }
    }

    function _shakeInput(uint256 len) internal pure returns (bytes memory b) {
        b = new bytes(len);
        unchecked {
            for (uint256 i = 0; i < len; i++) {
                b[i] = bytes1(uint8(i & 0xff));
            }
        }
    }
}
