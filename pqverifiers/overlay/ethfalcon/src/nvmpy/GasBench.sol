// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

interface IFalconVerify {
    function verify(bytes memory h, bytes memory salt, uint256[] memory s2, uint256[] memory ntth)
        external
        view
        returns (bool);
}

/// @notice gas of one verify, measured as in the repo's forge tests: gasleft()
///         around the external call (argument encoding, CALL, callee execution)
contract FalconGasBench {
    function measure(address v, bytes memory m, bytes memory salt, uint256[] memory s2, uint256[] memory ntth)
        external
        view
        returns (uint256 g, bool ok)
    {
        g = gasleft();
        ok = IFalconVerify(v).verify(m, salt, s2, ntth);
        g -= gasleft();
    }
}
