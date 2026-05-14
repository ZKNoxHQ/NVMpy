// Copyright (C) 2026 - ZKNOX
// SPDX-License-Identifier: MIT
// FILE: ZKNOX_dilithium_core_NVMpy.sol
// Description: dilithiumCore2 with two variants:
//   - dilithiumCore2View (legacy, uint256[] API throughout)
//   - dilithiumCore2ViewPacked (packed bytes API for NTT + vec ops, expected ~16% faster)
//
// Author: ZKNOX
pragma solidity ^0.8.25;

import {ZKNOX_NTT_dilithium_NVMpy} from "./ZKNOX_NTT_dilithium_NVMpy.sol";
import {
    PubKey,
    expandMat,
    matVecProductDilithium,
    vecSubMulMod
} from "../dilithium_baseline/ZKNOX_dilithium_utils.sol";
import {useHintDilithium} from "../dilithium_baseline/ZKNOX_hint.sol";
import {packU32BE, unpackU32BE, vecMulModPacked, vecAddModPacked, vecSubModPacked} from "./ZKNOX_packed_helpers.sol";

abstract contract ZKNOX_dilithium_core_NVMpy is ZKNOX_NTT_dilithium_NVMpy {

    uint256 constant Q = 8380417;

    constructor(address fwdAddr, address invAddr)
        ZKNOX_NTT_dilithium_NVMpy(fwdAddr, invAddr)
    {}

    /// @notice Legacy uint256[] version — kept for comparison/benchmarking.
    function dilithiumCore2View(
        PubKey memory pk,
        uint256[][] memory z,
        uint256[] memory cNtt,
        uint256[][] memory h,
        uint256[][] memory t1New
    ) internal view returns (bytes memory wPrimeBytes) {
        for (uint256 i = 0; i < 4; i++) {
            z[i] = nttFwView(z[i]);
        }
        uint256[][][] memory aHat = expandMat(pk.aHat);
        z = matVecProductDilithium(aHat, z);
        for (uint256 i = 0; i < 4; i++) {
            z[i] = nttInvView(vecSubMulMod(z[i], t1New[i], cNtt));
        }
        wPrimeBytes = useHintDilithium(h, z);
    }

    /// @notice Packed version: NTTs + matVec + vecSubMul via precompile 0x20 on packed bytes.
    /// @dev Same semantics as dilithiumCore2View. Saves ~95K gas per NTT × 9 ≈ 850K gas total.
    ///      Matrix multiplication uses precompile MUL+ADD on packed bytes (saves ~12K addmulmod EVM ops).
    function dilithiumCore2ViewPacked(
        PubKey memory pk,
        uint256[][] memory z,
        uint256[] memory cNtt,
        uint256[][] memory h,
        uint256[][] memory t1New
    ) internal view returns (bytes memory wPrimeBytes) {
        // 1. Pack z and cNtt and t1New once
        bytes[4] memory zPacked;
        for (uint256 i = 0; i < 4; i++) {
            zPacked[i] = packU32BE(z[i]);
            // Forward NTT in packed form (saves ~95K gas vs uint256[] API)
            zPacked[i] = nttFwViewPacked(zPacked[i]);
        }
        bytes memory cPacked = packU32BE(cNtt);
        bytes[4] memory t1Packed;
        for (uint256 i = 0; i < 4; i++) {
            t1Packed[i] = packU32BE(t1New[i]);
        }

        // 2. Expand aHat (still in uint256 form) and pack to bytes
        uint256[][][] memory aHat = expandMat(pk.aHat);
        bytes[4][4] memory aHatPacked;
        for (uint256 i = 0; i < 4; i++) {
            for (uint256 j = 0; j < 4; j++) {
                aHatPacked[i][j] = packU32BE(aHat[i][j]);
            }
        }

        // 3. For each row i: acc = Σ aHat[i][j] × z[j], then diff = acc - cNtt × t1[i], then inv NTT.
        uint256[][] memory result = new uint256[][](4);
        for (uint256 i = 0; i < 4; i++) {
            // acc = aHat[i][0] × z[0]
            bytes memory acc = vecMulModPacked(aHatPacked[i][0], zPacked[0], Q);
            for (uint256 j = 1; j < 4; j++) {
                bytes memory term = vecMulModPacked(aHatPacked[i][j], zPacked[j], Q);
                acc = vecAddModPacked(acc, term, Q);
            }
            // ct1 = cNtt × t1[i]
            bytes memory ct1 = vecMulModPacked(cPacked, t1Packed[i], Q);
            // diff = acc - ct1
            bytes memory diff = vecSubModPacked(acc, ct1, Q);
            // Inverse NTT in packed form
            diff = nttInvViewPacked(diff);
            // Unpack to uint256[] for useHintDilithium
            result[i] = unpackU32BE(diff);
        }

        // 4. Apply hint
        wPrimeBytes = useHintDilithium(h, result);
    }
}
