// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

interface IMLDSAVerify {
    function verify(bytes calldata pk, bytes calldata m, bytes calldata signature, bytes calldata ctx)
        external
        view
        returns (bool);
}

/// @notice gas of one verify (execution, calldata excluded), measured as in the repo's
///         forge benchmarks: gasleft() around the external call
contract MLDSAGasBench {
    function measure(address v, bytes calldata pk, bytes calldata m, bytes calldata sig)
        external
        view
        returns (uint256 g, bool ok)
    {
        g = gasleft();
        ok = IMLDSAVerify(v).verify(pk, m, sig, "");
        g -= gasleft();
    }

    function measureCtx(address v, bytes calldata pk, bytes calldata m, bytes calldata sig, bytes calldata ctx)
        external
        view
        returns (uint256 g, bool ok)
    {
        g = gasleft();
        ok = IMLDSAVerify(v).verify(pk, m, sig, ctx);
        g -= gasleft();
    }
}
