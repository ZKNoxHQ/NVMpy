// Copyright (C) 2026 - ZKNOX
// SPDX-License-Identifier: MIT
// FILE: BenchRunnerDilithiumBaseline.sol
// Description: Bench runner for the pure-Yul baseline Dilithium verifier
//              (no NVMpy precompiles). Mirrors BenchRunnerDilithiumNVMpy
//              so we can compare component-by-component.
//
// Author: ZKNOX
pragma solidity ^0.8.25;

import {ZKNOX_dilithium} from "../dilithium_baseline/ZKNOX_dilithium.sol";
import {nttFw, nttInv} from "../dilithium_baseline/ZKNOX_NTT_dilithium.sol";
import {sampleInBallNist} from "../dilithium_baseline/ZKNOX_SampleInBall.sol";
import {CtxShake, shakeInit, shakeUpdate, shakeDigest} from "../dilithium_baseline/ZKNOX_shake.sol";
import {useHintDilithium} from "../dilithium_baseline/ZKNOX_hint.sol";
import {
    PubKey,
    expandMat,
    expandVec,
    matVecProductDilithium,
    vecSubMulMod
} from "../dilithium_baseline/ZKNOX_dilithium_utils.sol";
import {SSTORE2} from "sstore2/SSTORE2.sol";

contract BenchRunnerDilithiumBaseline {
    ZKNOX_dilithium public immutable dilithium;
    address public pubKeyContract;
    bytes public sig;
    bytes public msgs;

    constructor() {
        dilithium = new ZKNOX_dilithium();
    }

    function setPubKey(bytes calldata publicKeyData) external {
        pubKeyContract = SSTORE2.write(publicKeyData);
    }

    function setSig(bytes calldata sigData) external { sig = sigData; }

    function setMsg(bytes calldata msgData) external { msgs = msgData; }

    /// @notice Full baseline verify (pure-Yul, no precompiles)
    function gasFullVerify() external view returns (uint256 g) {
        uint256 g0 = gasleft();
        bool ok = dilithium.verify(abi.encodePacked(pubKeyContract), msgs, sig, "");
        g = g0 - gasleft();
        require(ok, "baseline verify returned false");
    }

    /// @notice 1 forward NTT (pure-Yul on uint256[256])
    function gasNttFw() external view returns (uint256 g) {
        uint256[] memory a = _testPoly();
        uint256 g0 = gasleft();
        nttFw(a);
        g = g0 - gasleft();
    }

    /// @notice 1 inverse NTT
    function gasNttInv() external view returns (uint256 g) {
        uint256[] memory a = _testPoly();
        uint256 g0 = gasleft();
        nttInv(a);
        g = g0 - gasleft();
    }

    /// @notice SHAKE-256 baseline pure-EVM with outLen=32
    function gasShake256_32() external view returns (uint256 g) {
        bytes memory input = _shakeInput(64);
        uint256 g0 = gasleft();
        CtxShake memory ctx = shakeInit();
        ctx = shakeUpdate(ctx, input);
        shakeDigest(ctx, 32);
        g = g0 - gasleft();
    }

    /// @notice SHAKE-256 baseline pure-EVM with outLen=64
    function gasShake256_64() external view returns (uint256 g) {
        bytes memory input = _shakeInput(64 + msgs.length);
        uint256 g0 = gasleft();
        CtxShake memory ctx = shakeInit();
        ctx = shakeUpdate(ctx, input);
        shakeDigest(ctx, 64);
        g = g0 - gasleft();
    }

    /// @notice SHAKE-256 baseline pure-EVM with outLen=256 (sampleInBall scenario)
    function gasShake256_256() external view returns (uint256 g) {
        bytes memory input = _shakeInput(32);
        uint256 g0 = gasleft();
        CtxShake memory ctx = shakeInit();
        ctx = shakeUpdate(ctx, input);
        shakeDigest(ctx, 256);
        g = g0 - gasleft();
    }

    /// @notice sampleInBallNist baseline (pure-Yul with streaming SHAKE)
    function gasSampleInBall() external view returns (uint256 g) {
        bytes memory cTilde = _shakeInput(32);
        uint256 g0 = gasleft();
        sampleInBallNist(cTilde, 39, 8380417);
        g = g0 - gasleft();
    }

    /// @notice useHintDilithium isolated (one call on a typical input)
    function gasUseHint() external view returns (uint256 g) {
        // Construct h and r in a realistic shape
        uint256[][] memory r = new uint256[][](4);
        for (uint256 i = 0; i < 4; i++) {
            r[i] = _testPoly();
        }
        // h: 4×256, ~OMEGA bits set total. We construct it minimally.
        uint256[][] memory h = new uint256[][](4);
        for (uint256 i = 0; i < 4; i++) {
            h[i] = new uint256[](256);
            // sparse h
            for (uint256 k = 0; k < 20; k++) {
                h[i][k * 13 % 256] = 1;
            }
        }
        uint256 g0 = gasleft();
        useHintDilithium(h, r);
        g = g0 - gasleft();
    }

    /// @notice matVecProductDilithium isolated (4×4 matrix × 4-vector polynomial product)
    function gasMatVec() external view returns (uint256 g) {
        PubKey memory pk = _readPubKey();
        uint256[][] memory z = new uint256[][](4);
        for (uint256 i = 0; i < 4; i++) z[i] = _testPoly();
        uint256 g0 = gasleft();
        uint256[][][] memory aHat = expandMat(pk.aHat);
        matVecProductDilithium(aHat, z);
        g = g0 - gasleft();
    }

    /// @notice vecSubMulMod isolated (one call: a - b*c mod q over 256 entries)
    function gasVecSubMulMod() external view returns (uint256 g) {
        uint256[] memory a = _testPoly();
        uint256[] memory b = _testPoly();
        uint256[] memory c = _testPoly();
        uint256 g0 = gasleft();
        vecSubMulMod(a, b, c);
        g = g0 - gasleft();
    }

    /// @notice expandMat isolated (decoding 4×4 of 32 packed uint256 → 4×4×256 expanded)
    function gasExpandMat() external view returns (uint256 g) {
        PubKey memory pk = _readPubKey();
        uint256 g0 = gasleft();
        expandMat(pk.aHat);
        g = g0 - gasleft();
    }

    /// @notice expandVec isolated (t1 decode)
    function gasExpandVec() external view returns (uint256 g) {
        PubKey memory pk = _readPubKey();
        uint256 g0 = gasleft();
        expandVec(pk.t1);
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

    function _readPubKey() internal view returns (PubKey memory) {
        (bytes memory aHatEncoded, bytes memory tr, bytes memory t1Encoded) =
            abi.decode(SSTORE2.read(pubKeyContract), (bytes, bytes, bytes));
        uint256[][][] memory aHat = abi.decode(aHatEncoded, (uint256[][][]));
        uint256[][] memory t1 = abi.decode(t1Encoded, (uint256[][]));
        return PubKey({aHat: aHat, tr: tr, t1: t1});
    }
}
