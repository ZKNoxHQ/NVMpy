// Copyright (C) 2026 - ZKNOX
// SPDX-License-Identifier: MIT
// FILE: ZKNOX_NTT_dilithium_NVMpy.sol
// Description: Dilithium NTT via NVMpy precompile (0x20), drop-in replacement
//              for the pure-Yul nttFw/nttInv from ZKNOX_NTT_dilithium.sol.
//
// Two flavors:
//   - nttFwView(uint256[]) / nttInvView(uint256[])    legacy API (107K gas overhead/call)
//   - nttFwViewPacked(bytes) / nttInvViewPacked(bytes) packed API (~3K gas overhead/call)
//
// The packed flavor saves ~95K gas per NTT × 9 = ~850K gas per verify.
//
// Author: ZKNOX
pragma solidity ^0.8.25;

import {DilithiumNTT_Fwd} from "../dilithium/DilithiumNTT_Fwd.sol";
import {DilithiumNTT_Inv} from "../dilithium/DilithiumNTT_Inv.sol";

abstract contract ZKNOX_NTT_dilithium_NVMpy {
    DilithiumNTT_Fwd public immutable nttFwdContract;
    DilithiumNTT_Inv public immutable nttInvContract;

    constructor(address fwdAddr, address invAddr) {
        nttFwdContract = DilithiumNTT_Fwd(fwdAddr);
        nttInvContract = DilithiumNTT_Inv(invAddr);
    }

    /// @notice Forward NTT, uint256[] API (legacy, expensive marshalling).
    function nttFwView(uint256[] memory a) internal view returns (uint256[] memory) {
        return nttFwdContract.nttForward(a);
    }

    /// @notice Inverse NTT, uint256[] API (legacy).
    function nttInvView(uint256[] memory a) internal view returns (uint256[] memory) {
        return nttInvContract.nttInverse(a);
    }

    /// @notice Forward NTT, packed bytes API (256 × uint32 BE = 1024 bytes).
    /// @dev Saves ~95K gas vs uint256[] API by skipping ABI marshalling overhead.
    function nttFwViewPacked(bytes memory a) internal view returns (bytes memory) {
        return nttFwdContract.nttForwardPacked(a);
    }

    /// @notice Inverse NTT, packed bytes API.
    function nttInvViewPacked(bytes memory a) internal view returns (bytes memory) {
        return nttInvContract.nttInversePacked(a);
    }
}
