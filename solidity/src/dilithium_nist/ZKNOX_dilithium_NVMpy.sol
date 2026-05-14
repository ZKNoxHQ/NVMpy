// Copyright (C) 2026 - ZKNOX
// SPDX-License-Identifier: MIT
// FILE: ZKNOX_dilithium_NVMpy.sol
// Description: Dilithium FIPS 204 verifier with NVMpy precompile acceleration.
//   v2 — uses packed bytes flow throughout (saves ~16-20% gas).
//
// Author: ZKNOX
pragma solidity ^0.8.25;

import {SSTORE2} from "sstore2/SSTORE2.sol";
import {ZKNOX_dilithium_core_NVMpy} from "./ZKNOX_dilithium_core_NVMpy.sol";
import {sampleInBallNistView} from "./ZKNOX_SampleInBall_NVMpy.sol";
import {shake256} from "./ZKNOX_shake_NVMpy.sol";
import {dilithiumCore1} from "../dilithium_baseline/ZKNOX_dilithium_core.sol";
import {
    PubKey, Signature,
    q, expandVec, OMEGA, GAMMA_1_MINUS_BETA, TAU, slice
} from "../dilithium_baseline/ZKNOX_dilithium_utils.sol";
import {ISigVerifier} from "InterfaceVerifier/IVerifier.sol";

contract ZKNOX_dilithium_NVMpy is ZKNOX_dilithium_core_NVMpy, ISigVerifier {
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
        PubKey memory publicKey = _readPubKey(pubKeyAddress);

        if (ctx.length > 255) revert("ctx bytes must have length at most 255");
        bytes memory mPrime = abi.encodePacked(bytes1(0), bytes1(uint8(ctx.length)), ctx, m);

        Signature memory sig = Signature({
            cTilde: slice(signature, 0, 32),
            z: slice(signature, 32, 2304),
            h: slice(signature, 2336, 84)
        });

        return verifyInternal(publicKey, mPrime, sig);
    }

    function verify(bytes calldata pk, bytes32 m, bytes calldata signature)
        external view returns (bytes4)
    {
        address pkContractAddress;
        assembly { pkContractAddress := shr(96, calldataload(pk.offset)) }
        PubKey memory publicKey = _readPubKey(pkContractAddress);

        bytes memory mPrime = abi.encodePacked(bytes1(0), bytes1(0), m);

        Signature memory sig = Signature({
            cTilde: slice(signature, 0, 32),
            z: slice(signature, 32, 2304),
            h: slice(signature, 2336, 84)
        });

        if (verifyInternal(publicKey, mPrime, sig)) {
            return ISigVerifier.verify.selector;
        }
        return 0xFFFFFFFF;
    }

    function _readPubKey(address pointer) internal view returns (PubKey memory) {
        (bytes memory aHatEncoded, bytes memory tr, bytes memory t1Encoded) =
            abi.decode(SSTORE2.read(pointer), (bytes, bytes, bytes));
        uint256[][][] memory aHat = abi.decode(aHatEncoded, (uint256[][][]));
        uint256[][] memory t1 = abi.decode(t1Encoded, (uint256[][]));
        return PubKey({aHat: aHat, tr: tr, t1: t1});
    }

    function verifyInternal(PubKey memory pk, bytes memory mPrime, Signature memory signature)
        internal view returns (bool)
    {
        (bool foo, uint256 normH, uint256[][] memory h, uint256[][] memory z) =
            dilithiumCore1(signature);

        if (!foo) return false;
        if (normH > OMEGA) return false;

        {
            uint256 _q = q;
            uint256 _bound = GAMMA_1_MINUS_BETA;
            bool failed = false;
            assembly {
                for { let i := 0 } lt(i, 4) { i := add(i, 1) } {
                    let zi_ptr := mload(add(add(z, 32), mul(i, 32)))
                    let data_ptr := add(zi_ptr, 32)
                    for { let j := 0 } lt(j, 256) { j := add(j, 1) } {
                        let zij := mload(add(data_ptr, mul(j, 32)))
                        if and(gt(zij, _bound), gt(sub(_q, zij), _bound)) {
                            failed := 1
                        }
                    }
                }
            }
            if (failed) return false;
        }

        // sampleInBall + 1 forward NTT (for cNtt)
        uint256[] memory cNtt = sampleInBallNistView(signature.cTilde, TAU, q);
        cNtt = nttFwView(cNtt);    // Note: only 1 NTT here, marshalling is one-time

        uint256[][] memory t1New = expandVec(pk.t1);

        // ★ Use the packed flow for dilithiumCore2 — saves the bulk of the gas overhead
        bytes memory wPrimeBytes = dilithiumCore2ViewPacked(pk, z, cNtt, h, t1New);

        bytes memory mu = shake256(pk.tr, mPrime, 64);
        bytes32 finalHash = bytes32(shake256(mu, wPrimeBytes, 32));

        return finalHash == bytes32(signature.cTilde);
    }

    function gasVerify(
        bytes memory pk, bytes memory m, bytes memory signature, bytes memory ctx
    ) external view returns (uint256 g) {
        uint256 g0 = gasleft();
        this.verify(pk, m, signature, ctx);
        g = g0 - gasleft();
    }
}
