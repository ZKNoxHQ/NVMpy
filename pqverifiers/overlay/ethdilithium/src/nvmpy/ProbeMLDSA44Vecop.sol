// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import {dilithiumCore2Vecop} from "./ZKNOX_NTT_dilithium_vecop.sol";
import {
    dilithiumCore1PackedCalldata,
    checkPubKeyCalldata,
    KEY_BYTES,
    KEY_POLYS,
    POLY_BYTES
} from "../ZKNOX_dilithium_core_packed.sol";
import {shake256Any, sampleInBallFast} from "../ZKNOX_shake_fast.sol";

/// @notice ZKNOX_dilithium.verifyInternal (calldata form) cut by gasleft()
contract ProbeMLDSA44Vecop {
    address immutable helper;

    constructor(address h) {
        helper = h;
    }

    function segments(bytes calldata pk, bytes calldata m, bytes calldata signature)
        external
        view
        returns (uint256[6] memory g, bool ok)
    {
        uint256 t = gasleft();
        require(checkPubKeyCalldata(pk));
        bytes memory mPrime = abi.encodePacked(bytes1(0), bytes1(0), m);
        g[0] = t - gasleft();
        t = gasleft();
        (bool ok1, uint256[][] memory z, uint256[4] memory hintMasks) = dilithiumCore1PackedCalldata(signature);
        g[1] = t - gasleft();
        t = gasleft();
        uint256[] memory cNtt = sampleInBallFast(signature[0:32], helper);
        g[2] = t - gasleft();
        t = gasleft();
        bytes memory wPrimeBytes = dilithiumCore2Vecop(pk, z, cNtt, hintMasks);
        g[3] = t - gasleft();
        t = gasleft();
        bytes memory mu = shake256Any(abi.encodePacked(pk[KEY_POLYS * POLY_BYTES + 32:KEY_BYTES], mPrime), 64, helper);
        g[4] = t - gasleft();
        t = gasleft();
        bytes32 finalHash = bytes32(shake256Any(abi.encodePacked(mu, wPrimeBytes), 32, helper));
        g[5] = t - gasleft();
        ok = ok1 && finalHash == bytes32(signature[0:32]);
    }
}
