// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
import "./DilithiumNTT_Fwd.sol";
import "./DilithiumNTT_Inv.sol";
contract DilithiumNTT_Packed {
    uint256 constant Q = 8380417;
    uint256 constant NELEMS = 256;
    DilithiumNTT_Fwd public immutable fwd;
    DilithiumNTT_Inv public immutable inv;
    constructor() { fwd = new DilithiumNTT_Fwd(); inv = new DilithiumNTT_Inv(); }
    function nttForward(uint256[] memory a) public view returns (uint256[] memory) { return fwd.nttForward(a); }
    function nttInverse(uint256[] memory a) public view returns (uint256[] memory) { return inv.nttInverse(a); }
    function gasNttForward() external view returns (uint256) { return fwd.gasNttForward(); }
    function gasNttInverse() external view returns (uint256) { return inv.gasNttInverse(); }
    function testRoundtrip() external view returns (bool) {
        uint256[] memory a = _testPoly();
        uint256[] memory rec = inv.nttInverse(fwd.nttForward(a));
        for (uint256 i = 0; i < NELEMS; i++) require(rec[i] == a[i], "roundtrip");
        return true;
    }
    function testZero() external view returns (bool) {
        uint256[] memory z = new uint256[](NELEMS);
        uint256[] memory f = fwd.nttForward(z);
        for (uint256 i = 0; i < NELEMS; i++) require(f[i] == 0, "NTT(0)");
        uint256[] memory r = inv.nttInverse(f);
        for (uint256 i = 0; i < NELEMS; i++) require(r[i] == 0, "iNTT(0)");
        return true;
    }
    function testLinearity() external view returns (bool) {
        uint256[] memory a = new uint256[](NELEMS);
        uint256[] memory b = new uint256[](NELEMS);
        for (uint256 i = 0; i < NELEMS; i++) { a[i] = (i * 37 + 5) % Q; b[i] = (i * 73 + 11) % Q; }
        uint256[] memory apb = new uint256[](NELEMS);
        for (uint256 i = 0; i < NELEMS; i++) { uint256 s = a[i] + b[i]; apb[i] = s >= Q ? s - Q : s; }
        uint256[] memory n_apb = fwd.nttForward(apb);
        uint256[] memory nA = fwd.nttForward(a);
        uint256[] memory nB = fwd.nttForward(b);
        for (uint256 i = 0; i < NELEMS; i++) {
            uint256 s = nA[i] + nB[i];
            require(n_apb[i] == (s >= Q ? s - Q : s), "linearity");
        }
        return true;
    }
    function testRange() external view returns (bool) {
        uint256[] memory a = new uint256[](NELEMS);
        for (uint256 i = 0; i < NELEMS; i++) a[i] = (i * 123 + 7) % Q;
        uint256[] memory f = fwd.nttForward(a);
        for (uint256 i = 0; i < NELEMS; i++) require(f[i] < Q, "fwd range");
        uint256[] memory r = inv.nttInverse(f);
        for (uint256 i = 0; i < NELEMS; i++) require(r[i] < Q, "inv range");
        return true;
    }
    function testPolyMulIdentity() external view returns (bool) {
        uint256[] memory a = _testPoly();
        uint256[] memory id = new uint256[](NELEMS); id[0] = 1;
        uint256[] memory nA = fwd.nttForward(a);
        uint256[] memory nI = fwd.nttForward(id);
        uint256[] memory nC = new uint256[](NELEMS);
        for (uint256 i = 0; i < NELEMS; i++) nC[i] = mulmod(nA[i], nI[i], Q);
        uint256[] memory c = inv.nttInverse(nC);
        for (uint256 i = 0; i < NELEMS; i++) require(c[i] == a[i], "identity");
        return true;
    }
    function testConvolution() external view returns (bool) {
        uint256[] memory a = new uint256[](NELEMS);
        uint256[] memory b = new uint256[](NELEMS);
        a[0] = 1; a[1] = 2; a[2] = 3; b[0] = 4; b[1] = 5;
        uint256[] memory nA = fwd.nttForward(a);
        uint256[] memory nB = fwd.nttForward(b);
        uint256[] memory nC = new uint256[](NELEMS);
        for (uint256 i = 0; i < NELEMS; i++) nC[i] = mulmod(nA[i], nB[i], Q);
        uint256[] memory c = inv.nttInverse(nC);
        require(c[0]==4,"c0"); require(c[1]==13,"c1"); require(c[2]==22,"c2"); require(c[3]==15,"c3");
        for (uint256 i = 4; i < NELEMS; i++) require(c[i] == 0, "tail");
        return true;
    }
    function runAllTests() external view returns (string memory) {
        this.testRoundtrip(); this.testZero(); this.testLinearity();
        this.testRange(); this.testPolyMulIdentity(); this.testConvolution();
        return "ALL PACKED NTT TESTS PASSED";
    }
    function _testPoly() internal pure returns (uint256[] memory a) {
        a = new uint256[](NELEMS);
        for (uint256 i = 0; i < NELEMS; i++) a[i] = (i * 37 + 5) % Q;
    }
    /// @notice Hash of packed NTT output for cross-check with opcode implementation
    function nttForwardHash() external view returns (bytes32) {
        uint256[] memory r = fwd.nttForward(_testPoly());
        return _hashPacked(r);
    }
    function nttInverseHash() external view returns (bytes32) {
        uint256[] memory r = inv.nttInverse(_testPoly());
        return _hashPacked(r);
    }
    function _hashPacked(uint256[] memory r) internal pure returns (bytes32 h) {
        assembly {
            let buf := mload(0x40)
            let src := add(r, 32)
            for { let i := 0 } lt(i, 32) { i := add(i, 1) } {
                let b := mul(i, 256)
                let w := shl(224, and(mload(add(src, b)), 0xffffffff))
                w := or(w, shl(192, and(mload(add(src, add(b,  32))), 0xffffffff)))
                w := or(w, shl(160, and(mload(add(src, add(b,  64))), 0xffffffff)))
                w := or(w, shl(128, and(mload(add(src, add(b,  96))), 0xffffffff)))
                w := or(w, shl( 96, and(mload(add(src, add(b, 128))), 0xffffffff)))
                w := or(w, shl( 64, and(mload(add(src, add(b, 160))), 0xffffffff)))
                w := or(w, shl( 32, and(mload(add(src, add(b, 192))), 0xffffffff)))
                w := or(w,          and(mload(add(src, add(b, 224))), 0xffffffff))
                mstore(add(buf, shl(5, i)), w)
            }
            h := keccak256(buf, 1024)
        }
    }
}
