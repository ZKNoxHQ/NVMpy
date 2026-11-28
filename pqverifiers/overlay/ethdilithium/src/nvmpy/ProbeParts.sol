// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import {useHintPacked} from "../ZKNOX_dilithium_core_packed.sol";
import {_vdNttFwd4, _vdNttFwd1, _vdNttInv4, _VD_TABLES} from "./ZKNOX_NTT_dilithium_vecop.sol";

/// @notice parts of ML-DSA-44 core2: the repo useHintPacked (UseHint + w1 encoding, replaced by
///         VECOP in the NVMpy core2 since 0.4.1) and the batched VECOP NTTs
contract ProbeParts {
    function hint(uint256[4] memory masks, uint256[][] memory w) external view returns (uint256 g) {
        g = gasleft();
        useHintPacked(masks, w);
        g -= gasleft();
    }

    function ntts() external view returns (uint256 gf4, uint256 gf1, uint256 gi4, uint256 gtab) {
        uint256 g = gasleft();
        bytes memory tabs = _VD_TABLES;
        gtab = g - gasleft();
        uint256 B;
        uint256 tw;
        assembly ("memory-safe") {
            B := mload(0x40)
            mstore(0x40, add(B, 30000))
            tw := add(tabs, 32)
            // touch the scratch so that its expansion is not charged to the transforms
            mstore(add(B, 29968), 1)
        }
        g = gasleft();
        _vdNttFwd4(B, tw);
        gf4 = g - gasleft();
        g = gasleft();
        _vdNttFwd1(B, tw);
        gf1 = g - gasleft();
        g = gasleft();
        _vdNttInv4(B, tw);
        gi4 = g - gasleft();
    }
}
