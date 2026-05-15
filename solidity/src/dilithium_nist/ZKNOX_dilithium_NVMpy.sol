// Copyright (C) 2026 - ZKNOX
// SPDX-License-Identifier: MIT  
// FILE: ZKNOX_dilithium_NVMpy.sol  (v4 — pre-allocate aHat/t1 packed, then verify)
//
// Hypothèse: dans v2/v3, slicing raw INSIDE the matVec loop may cause memory 
// aliasing or share state with intermediate buffers. v4 PRE-ALLOCATES bytes[4][4] 
// aHatPacked BEFORE matVec, identical to v1's pattern.
pragma solidity ^0.8.25;

import {SSTORE2} from "sstore2/SSTORE2.sol";
import {ZKNOX_dilithium_core_NVMpy} from "./ZKNOX_dilithium_core_NVMpy.sol";
import {sampleInBallNistView} from "./ZKNOX_SampleInBall_NVMpy.sol";
import {shake256} from "./ZKNOX_shake_NVMpy.sol";
import {dilithiumCore1} from "../dilithium_baseline/ZKNOX_dilithium_core.sol";
import {useHintDilithium} from "../dilithium_baseline/ZKNOX_hint.sol";
import {
    Signature, q, OMEGA, GAMMA_1_MINUS_BETA, TAU, slice
} from "../dilithium_baseline/ZKNOX_dilithium_utils.sol";
import {ISigVerifier} from "InterfaceVerifier/IVerifier.sol";
import {
    packU32BE, vecMulModPacked, vecAddModPacked, vecSubModPacked, unpackU32BE
} from "./ZKNOX_packed_helpers.sol";

contract ZKNOX_dilithium_NVMpy is ZKNOX_dilithium_core_NVMpy, ISigVerifier {

    uint256 constant TR_OFFSET   = 16384;
    uint256 constant TR_LEN      = 64;
    uint256 constant T1_OFFSET   = 16448;
    uint256 constant TOTAL_LEN_PACKED = 20544;

    constructor(address dilithiumNttFwd, address dilithiumNttInv)
        ZKNOX_dilithium_core_NVMpy(dilithiumNttFwd, dilithiumNttInv)
    {}

    function setKey(bytes memory pubkey) external returns (bytes memory) {
        address pointer = SSTORE2.write(pubkey);
        return abi.encodePacked(pointer);
    }

    function verify(bytes memory pk, bytes memory m, bytes memory signature, bytes memory ctx)
        external view returns (bool)
    {
        address pubKeyAddress;
        assembly { pubKeyAddress := mload(add(pk, 20)) }
        if (ctx.length > 255) revert("ctx bytes must have length at most 255");
        bytes memory mPrime = abi.encodePacked(bytes1(0), bytes1(uint8(ctx.length)), ctx, m);
        Signature memory sig = Signature({
            cTilde: slice(signature, 0, 32),
            z: slice(signature, 32, 2304),
            h: slice(signature, 2336, 84)
        });
        return verifyInternal(pubKeyAddress, mPrime, sig);
    }

    function verify(bytes calldata pk, bytes32 m, bytes calldata signature)
        external view returns (bytes4)
    {
        address pkContractAddress;
        assembly { pkContractAddress := shr(96, calldataload(pk.offset)) }
        bytes memory mPrime = abi.encodePacked(bytes1(0), bytes1(0), m);
        Signature memory sig = Signature({
            cTilde: slice(signature, 0, 32),
            z: slice(signature, 32, 2304),
            h: slice(signature, 2336, 84)
        });
        if (verifyInternal(pkContractAddress, mPrime, sig)) return ISigVerifier.verify.selector;
        return 0xFFFFFFFF;
    }

    function verifyInternal(address pubKeyAddress, bytes memory mPrime, Signature memory signature)
        internal view returns (bool)
    {
        (bool foo, uint256 normH, uint256[][] memory h, uint256[][] memory z) =
            dilithiumCore1(signature);
        if (!foo) return false;
        if (normH > OMEGA) return false;
        {
            uint256 _q = q; uint256 _bound = GAMMA_1_MINUS_BETA; bool failed = false;
            assembly {
                for { let i := 0 } lt(i, 4) { i := add(i, 1) } {
                    let zi_ptr := mload(add(add(z, 32), mul(i, 32)))
                    let data_ptr := add(zi_ptr, 32)
                    for { let j := 0 } lt(j, 256) { j := add(j, 1) } {
                        let zij := mload(add(data_ptr, mul(j, 32)))
                        if and(gt(zij, _bound), gt(sub(_q, zij), _bound)) { failed := 1 }
                    }
                }
            }
            if (failed) return false;
        }

        bytes memory raw = SSTORE2.read(pubKeyAddress);
        require(raw.length == TOTAL_LEN_PACKED, "bad pubkey size");

        // ★ PRE-ALLOCATE all packed sub-buffers BEFORE matVec, mimicking v1's pattern
        bytes[4][4] memory aHatPacked;
        for (uint256 i = 0; i < 4; i++) {
            for (uint256 j = 0; j < 4; j++) {
                aHatPacked[i][j] = _slice1024(raw, (i * 4 + j) * 1024);
            }
        }
        bytes[4] memory t1Packed;
        for (uint256 i = 0; i < 4; i++) {
            t1Packed[i] = _slice1024(raw, T1_OFFSET + i * 1024);
        }
        bytes memory tr = _sliceN(raw, TR_OFFSET, TR_LEN);

        // sampleInBall + 1 forward NTT
        uint256[] memory cNtt = sampleInBallNistView(signature.cTilde, TAU, q);
        cNtt = nttFwView(cNtt);

        bytes[4] memory zPacked;
        for (uint256 i = 0; i < 4; i++) {
            zPacked[i] = packU32BE(z[i]);
            zPacked[i] = nttFwViewPacked(zPacked[i]);
        }
        bytes memory cPacked = packU32BE(cNtt);

        // matVec, identical to v1 but with our slices instead of expand+pack
        uint256[][] memory result = new uint256[][](4);
        for (uint256 i = 0; i < 4; i++) {
            bytes memory acc = vecMulModPacked(aHatPacked[i][0], zPacked[0], q);
            for (uint256 j = 1; j < 4; j++) {
                bytes memory term = vecMulModPacked(aHatPacked[i][j], zPacked[j], q);
                acc = vecAddModPacked(acc, term, q);
            }
            bytes memory ct1 = vecMulModPacked(cPacked, t1Packed[i], q);
            bytes memory diff = vecSubModPacked(acc, ct1, q);
            diff = nttInvViewPacked(diff);
            result[i] = unpackU32BE(diff);
        }

        bytes memory wPrimeBytes = useHintDilithium(h, result);
        bytes memory mu = shake256(tr, mPrime, 64);
        bytes32 finalHash = bytes32(shake256(mu, wPrimeBytes, 32));

        return finalHash == bytes32(signature.cTilde);
    }

    /// @dev Slice 1024 bytes from packed pubkey raw via manual mload/mstore loop.
    function _slice1024(bytes memory data, uint256 offset) internal pure returns (bytes memory r) {
        r = new bytes(1024);
        assembly ("memory-safe") {
            let src := add(add(data, 32), offset)
            let dst := add(r, 32)
            for { let i := 0 } lt(i, 32) { i := add(i, 1) } {
                mstore(add(dst, mul(i, 32)), mload(add(src, mul(i, 32))))
            }
        }
    }

    function _sliceN(bytes memory data, uint256 offset, uint256 len) internal pure returns (bytes memory r) {
        r = new bytes(len);
        for (uint256 i = 0; i < len; i++) {
            r[i] = data[offset + i];
        }
    }
}
