// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title ShakeTest — On-chain SHAKE-256 tests against NIST FIPS 202 vectors
/// @notice Precompile at 0x21. SHAKE-256 only (Falcon use case).
///
/// Precompile ABI:
///   Input:  [0..31]  mode=256  [32..63] outLen  [64..] data
///   Output: outLen bytes of SHAKE-256 XOF output

contract ShakeTest {

    address constant SHAKE = address(0x21);

    function callShake256(uint256 outLen, bytes memory data)
        internal view returns (bytes memory)
    {
        bytes memory input = abi.encodePacked(
            bytes32(uint256(256)),
            bytes32(outLen),
            data
        );
        (bool ok, bytes memory result) = SHAKE.staticcall(input);
        require(ok, "SHAKE staticcall failed");
        require(result.length == outLen, "output length mismatch");
        return result;
    }

    function getWord(bytes memory b, uint256 offset) internal pure returns (bytes32 w) {
        assembly { w := mload(add(add(b, 32), offset)) }
    }

    // ═══════════════════════════════════════════════════════════════
    //  NIST FIPS 202 Reference Vectors — SHAKE-256
    // ═══════════════════════════════════════════════════════════════

    /// @notice SHAKE-256("", 32) — empty message
    function testEmpty32() external view returns (bool) {
        bytes memory out = callShake256(32, "");
        require(
            getWord(out, 0) == 0x46b9dd2b0ba88d13233b3feb743eeb243fcd52ea62b81b82b50c27646ed5762f,
            "SHAKE-256('',32) mismatch"
        );
        return true;
    }

    /// @notice SHAKE-256("", 64) — empty message, extended output
    function testEmpty64() external view returns (bool) {
        bytes memory out = callShake256(64, "");
        require(
            getWord(out, 0) == 0x46b9dd2b0ba88d13233b3feb743eeb243fcd52ea62b81b82b50c27646ed5762f,
            "SHAKE-256('',64) word0"
        );
        require(
            getWord(out, 32) == 0xd75dc4ddd8c0f200cb05019d67b592f6fc821c49479ab48640292eacb3b7c4be,
            "SHAKE-256('',64) word1"
        );
        return true;
    }

    /// @notice SHAKE-256("abc", 32)
    function testAbc32() external view returns (bool) {
        bytes memory out = callShake256(32, "abc");
        require(
            getWord(out, 0) == 0x483366601360a8771c6863080cc4114d8db44530f8f1e1ee4f94ea37e78b5739,
            "SHAKE-256('abc',32) mismatch"
        );
        return true;
    }

    /// @notice SHAKE-256("abc", 64) — verify both 32-byte words
    function testAbc64() external view returns (bool) {
        bytes memory out = callShake256(64, "abc");
        require(
            getWord(out, 0) == 0x483366601360a8771c6863080cc4114d8db44530f8f1e1ee4f94ea37e78b5739,
            "SHAKE-256('abc',64) word0"
        );
        require(
            getWord(out, 32) == 0xd5a15bef186a5386c75744c0527e1faa9f8726e462a12a4feb06bd8801e751e4,
            "SHAKE-256('abc',64) word1"
        );
        return true;
    }

    /// @notice SHAKE-256(448-bit message, 32)
    /// Input: "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"
    function testNist448bit() external view returns (bool) {
        bytes memory out = callShake256(32, "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq");
        require(
            getWord(out, 0) == 0x4d8c2dd2435a0128eefbb8c36f6f87133a7911e18d979ee1ae6be5d4fd2e3329,
            "SHAKE-256(448bit,32) mismatch"
        );
        return true;
    }

    /// @notice SHAKE-256(896-bit message, 64)
    /// Input: "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmno
    ///         ijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu"
    function testNist896bit() external view returns (bool) {
        bytes memory out = callShake256(
            64,
            "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu"
        );
        require(
            getWord(out, 0) == 0x98be04516c04cc73593fef3ed0352ea9f6443942d6950e29a372a681c3deaf45,
            "SHAKE-256(896bit,64) word0"
        );
        require(
            getWord(out, 32) == 0x35423709b02843948684e029010badcc0acd8303fc85fdad3eabf4f78cae1656,
            "SHAKE-256(896bit,64) word1"
        );
        return true;
    }

    // ═══════════════════════════════════════════════════════════════
    //  XOF Consistency Tests
    // ═══════════════════════════════════════════════════════════════

    /// @notice XOF prefix: SHAKE-256("test",32) == first 32 bytes of SHAKE-256("test",64)
    function testXofPrefix() external view returns (bool) {
        bytes memory short = callShake256(32, "test");
        bytes memory long_ = callShake256(64, "test");
        require(getWord(short, 0) == getWord(long_, 0), "XOF prefix mismatch");
        return true;
    }

    /// @notice XOF long: SHAKE-256("test",1024) first 32 bytes == SHAKE-256("test",32)
    function testXofLong() external view returns (bool) {
        bytes memory short = callShake256(32, "test");
        bytes memory long_ = callShake256(1024, "test");
        require(long_.length == 1024, "wrong length");
        require(getWord(short, 0) == getWord(long_, 0), "long/short prefix mismatch");
        return true;
    }

    /// @notice Determinism: identical inputs → identical outputs
    function testDeterminism() external view returns (bool) {
        bytes memory a = callShake256(32, "determinism");
        bytes memory b = callShake256(32, "determinism");
        require(getWord(a, 0) == getWord(b, 0), "not deterministic");
        return true;
    }

    /// @notice Collision resistance: different inputs → different outputs
    function testDifferentInputs() external view returns (bool) {
        bytes memory a = callShake256(32, "input A");
        bytes memory b = callShake256(32, "input B");
        require(getWord(a, 0) != getWord(b, 0), "collision");
        return true;
    }

    /// @notice SHAKE-256 with Falcon hash-to-point size (40B in, 2048B out)
    /// Verifies output length and XOF prefix consistency
    function testFalconHashToPoint() external view returns (bool) {
        // Simulated nonce||msg (40 bytes)
        bytes memory data = hex"000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f2021222324252627";
        bytes memory out2048 = callShake256(2048, data);
        require(out2048.length == 2048, "wrong length");
        // First 32 bytes must match short call
        bytes memory out32 = callShake256(32, data);
        require(getWord(out32, 0) == getWord(out2048, 0), "Falcon h2p prefix mismatch");
        return true;
    }

    // ═══════════════════════════════════════════════════════════════
    //  Gas Measurement
    // ═══════════════════════════════════════════════════════════════

    /// @notice Gas: SHAKE-256(64B input, 32B output)
    function gasShake256_64_32() external view returns (uint256 g) {
        bytes memory input = abi.encodePacked(
            bytes32(uint256(256)), bytes32(uint256(32)), new bytes(64)
        );
        uint256 g0 = gasleft();
        (bool ok,) = SHAKE.staticcall(input);
        g = g0 - gasleft();
        require(ok);
    }

    /// @notice Gas: SHAKE-256(40B input, 2048B output) — Falcon hash-to-point
    function gasShake256_40_2048() external view returns (uint256 g) {
        bytes memory input = abi.encodePacked(
            bytes32(uint256(256)), bytes32(uint256(2048)), new bytes(40)
        );
        uint256 g0 = gasleft();
        (bool ok,) = SHAKE.staticcall(input);
        g = g0 - gasleft();
        require(ok);
    }

    /// @notice Gas: SHAKE-256(40B input, 10240B output) — Falcon SamplerZ
    function gasShake256_40_10240() external view returns (uint256 g) {
        bytes memory input = abi.encodePacked(
            bytes32(uint256(256)), bytes32(uint256(10240)), new bytes(40)
        );
        uint256 g0 = gasleft();
        (bool ok,) = SHAKE.staticcall(input);
        g = g0 - gasleft();
        require(ok);
    }

    /// @notice Run all tests
    function testAll() external view returns (string memory) {
        this.testEmpty32();
        this.testEmpty64();
        this.testAbc32();
        this.testAbc64();
        this.testNist448bit();
        this.testNist896bit();
        this.testXofPrefix();
        this.testXofLong();
        this.testDeterminism();
        this.testDifferentInputs();
        this.testFalconHashToPoint();
        return "ALL SHAKE-256 TESTS PASSED";
    }
}
