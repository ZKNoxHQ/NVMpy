// Copyright (C) 2026 - ZKNOX
// SPDX-License-Identifier: MIT
// FILE: BenchRunnerDilithiumNVMpy.sol  (v3 — adds expandMat/dilithiumCore1/packing profiling)
// Author: ZKNOX
pragma solidity ^0.8.25;

import {ZKNOX_dilithium_NVMpy} from "./ZKNOX_dilithium_NVMpy.sol";
import {DilithiumNTT_Fwd} from "../dilithium/DilithiumNTT_Fwd.sol";
import {DilithiumNTT_Inv} from "../dilithium/DilithiumNTT_Inv.sol";
import {sampleInBallNistView} from "./ZKNOX_SampleInBall_NVMpy.sol";
import {shake256} from "./ZKNOX_shake_NVMpy.sol";
import {SSTORE2} from "sstore2/SSTORE2.sol";
import {PubKey, Signature, expandMat, expandVec, slice} from "../dilithium_baseline/ZKNOX_dilithium_utils.sol";
import {dilithiumCore1} from "../dilithium_baseline/ZKNOX_dilithium_core.sol";
import {packU32BE, unpackU32BE, vecMulModPacked, vecAddModPacked, vecSubModPacked} from "./ZKNOX_packed_helpers.sol";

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

    // ─────────────────────────────────────────────────────────────────────
    // FULL verify (reference)
    // ─────────────────────────────────────────────────────────────────────
    function gasFullVerify() external view returns (uint256 g) {
        uint256 g0 = gasleft();
        bool ok = dilithium.verify(abi.encodePacked(pubKeyContract), msgs, sig, "");
        g = g0 - gasleft();
        require(ok, "verify returned false");
    }

    // ─────────────────────────────────────────────────────────────────────
    // _readPubKey (from v2)
    // ─────────────────────────────────────────────────────────────────────
    function gasReadPubKey() external view returns (uint256 g) {
        uint256 g0 = gasleft();
        (bytes memory aHatEnc, bytes memory tr, bytes memory t1Enc) =
            abi.decode(SSTORE2.read(pubKeyContract), (bytes, bytes, bytes));
        uint256[][][] memory aHat = abi.decode(aHatEnc, (uint256[][][]));
        uint256[][] memory t1 = abi.decode(t1Enc, (uint256[][]));
        PubKey memory pk = PubKey({aHat: aHat, tr: tr, t1: t1});
        g = g0 - gasleft();
        if (pk.aHat.length != 4) revert();
    }

    // ─────────────────────────────────────────────────────────────────────
    // NEW: dilithiumCore1 — decode hint h, decode z, norm check
    // ─────────────────────────────────────────────────────────────────────
    function gasDilithiumCore1() external view returns (uint256 g) {
        Signature memory s = Signature({
            cTilde: slice(sig, 0, 32),
            z: slice(sig, 32, 2304),
            h: slice(sig, 2336, 84)
        });
        uint256 g0 = gasleft();
        (bool foo, uint256 normH, uint256[][] memory h, uint256[][] memory z) = dilithiumCore1(s);
        g = g0 - gasleft();
        if (!foo || h.length != 4 || z.length != 4 || normH > 1000) revert();
    }

    // ─────────────────────────────────────────────────────────────────────
    // NEW: expandMat / expandVec on the real pubkey
    // ─────────────────────────────────────────────────────────────────────
    function gasExpandMat() external view returns (uint256 g) {
        PubKey memory pk = _readPk();
        uint256 g0 = gasleft();
        uint256[][][] memory aHat = expandMat(pk.aHat);
        g = g0 - gasleft();
        if (aHat.length != 4) revert();
    }

    function gasExpandVec() external view returns (uint256 g) {
        PubKey memory pk = _readPk();
        uint256 g0 = gasleft();
        uint256[][] memory t1 = expandVec(pk.t1);
        g = g0 - gasleft();
        if (t1.length != 4) revert();
    }

    // ─────────────────────────────────────────────────────────────────────
    // NEW: packing overhead — total pack of 25 polynomials
    // ─────────────────────────────────────────────────────────────────────
    function gasPackingAll() external view returns (uint256 g) {
        PubKey memory pk = _readPk();
        uint256[][][] memory aHat = expandMat(pk.aHat);
        uint256[][] memory t1 = expandVec(pk.t1);
        uint256[] memory testPoly = _testPoly();
        uint256 g0 = gasleft();
        // 16 aHat poly packs
        bytes memory tmp;
        for (uint256 i = 0; i < 4; i++) {
            for (uint256 j = 0; j < 4; j++) {
                tmp = packU32BE(aHat[i][j]);
            }
        }
        // 4 z + 1 cNtt + 4 t1 packs
        for (uint256 i = 0; i < 4; i++) tmp = packU32BE(testPoly);
        tmp = packU32BE(testPoly);
        for (uint256 i = 0; i < 4; i++) tmp = packU32BE(t1[i]);
        g = g0 - gasleft();
        if (tmp.length == 0) revert();
    }

    function gasUnpackingAll() external view returns (uint256 g) {
        bytes memory packed = packU32BE(_testPoly());
        uint256 g0 = gasleft();
        // 4 result unpacks
        uint256[] memory tmp;
        for (uint256 i = 0; i < 4; i++) tmp = unpackU32BE(packed);
        g = g0 - gasleft();
        if (tmp.length == 0) revert();
    }

    // ─────────────────────────────────────────────────────────────────────
    // Single pack/unpack cost
    // ─────────────────────────────────────────────────────────────────────
    function gasPackOne() external view returns (uint256 g) {
        uint256[] memory a = _testPoly();
        uint256 g0 = gasleft();
        bytes memory b = packU32BE(a);
        g = g0 - gasleft();
        if (b.length != 1024) revert();
    }

    function gasUnpackOne() external view returns (uint256 g) {
        bytes memory b = packU32BE(_testPoly());
        uint256 g0 = gasleft();
        uint256[] memory a = unpackU32BE(b);
        g = g0 - gasleft();
        if (a.length != 256) revert();
    }

    // ─────────────────────────────────────────────────────────────────────
    // From v1: NTT + SHAKE + sampleInBall (kept for completeness)
    // ─────────────────────────────────────────────────────────────────────
    function gasNttFwd() external view returns (uint256 g) {
        uint256[] memory a = _testPoly();
        uint256 g0 = gasleft();
        fwdContract.nttForward(a);
        g = g0 - gasleft();
    }
    function gasNttInv() external view returns (uint256 g) {
        uint256[] memory a = _testPoly();
        uint256 g0 = gasleft();
        invContract.nttInverse(a);
        g = g0 - gasleft();
    }
    function gasShake256_32() external view returns (uint256 g) {
        bytes memory input = _shakeInput(64);
        uint256 g0 = gasleft();
        shake256(input, 32);
        g = g0 - gasleft();
    }
    function gasShake256_64() external view returns (uint256 g) {
        bytes memory input = _shakeInput(64 + msgs.length);
        uint256 g0 = gasleft();
        shake256(input, 64);
        g = g0 - gasleft();
    }
    function gasShake256_256() external view returns (uint256 g) {
        bytes memory input = _shakeInput(32);
        uint256 g0 = gasleft();
        shake256(input, 256);
        g = g0 - gasleft();
    }
    function gasSampleInBall() external view returns (uint256 g) {
        bytes memory cTilde = _shakeInput(32);
        uint256 g0 = gasleft();
        sampleInBallNistView(cTilde, 39, 8380417);
        g = g0 - gasleft();
    }

    // ─── helpers ──────────────────────────────────────────────────────────
    function _readPk() internal view returns (PubKey memory) {
        (bytes memory aHatEnc, bytes memory tr, bytes memory t1Enc) =
            abi.decode(SSTORE2.read(pubKeyContract), (bytes, bytes, bytes));
        uint256[][][] memory aHat = abi.decode(aHatEnc, (uint256[][][]));
        uint256[][] memory t1 = abi.decode(t1Enc, (uint256[][]));
        return PubKey({aHat: aHat, tr: tr, t1: t1});
    }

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
