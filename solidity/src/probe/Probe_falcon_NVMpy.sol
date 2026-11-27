// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;
import "../falcon_nist/ZKNOX_falcon_NVMpy.sol";

contract Probe_falcon_NVMpy is ZKNOX_falcon_NVMpy {
    function verifyProfiled(bytes memory h, bytes memory salt, uint256[] memory s2, uint256[] memory ntth)
        external view returns (uint256[8] memory g)
    {
        g[0] = gasleft();
        uint256 B;
        assembly ("memory-safe") { B := mload(0x40) mstore(0x40, add(B, 34816)) }
        uint256 hashedOff = B + 18432;
        _hashToPointNIST_inline(salt, h, hashedOff);
        g[1] = gasleft();
        _unpackCompactToU32(s2, B + 2144);
        g[2] = gasleft();
        _nttFwdPacked(B);
        g[3] = gasleft();
        _unpackCompactToU32(ntth, B + 4192);
        _vecMulModPacked(B);
        assembly ("memory-safe") { mcopy(add(B, 2144), add(B, 8288), 2048) }
        g[4] = gasleft();
        _nttInvPacked(B);
        g[5] = gasleft();
        bool ok = _normalizeExpanded(B + 2144, s2, hashedOff);
        g[6] = gasleft();
        g[7] = ok ? 1 : 0;
    }
}
