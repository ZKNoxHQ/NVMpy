// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import {falconProduct8} from "../ZKNOX_NTT_falcon8.sol";
import {falconProduct8Vecop} from "./ZKNOX_NTT_falcon8_vecop.sol";

/// @notice gas of the s1 chain (gasleft() deltas inside each function), repo against VECOP
contract ProductProbe512 {
    function repo(uint256[] memory s2, uint256[] memory h) external view returns (uint256 g, uint256[] memory a) {
        g = gasleft();
        a = falconProduct8(s2, h);
        g -= gasleft();
    }

    function vecop(uint256[] memory s2, uint256[] memory h) external view returns (uint256 g, uint256[] memory a) {
        g = gasleft();
        a = falconProduct8Vecop(s2, h);
        g -= gasleft();
    }
}
