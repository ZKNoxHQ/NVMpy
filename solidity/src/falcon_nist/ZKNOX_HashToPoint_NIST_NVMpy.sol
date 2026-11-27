// SPDX-License-Identifier: MIT
// Copyright (C) 2025-2026 - ZKNOX
pragma solidity ^0.8.25;

// ZKNOX_HashToPoint_NIST_NVMpy
//
// NIST Falcon round-3 hash-to-point implementation that delegates SHAKE-256 to the
// NVMpy SHAKE precompile at address 0x21 instead of running Keccak-f[1600] in
// pure EVM bytecode.
//
// Produces the same 512-coefficient output as `hashToPointNIST` from
// ZKNOX_HashToPoint.sol in the falcon repo.
//
// Algorithm:
//   1. Concatenate salt || msgHash (40 + 32 = 72 bytes input)
//   2. Squeeze SHAKE-256 with 2048 bytes output (covers >99.999% of inputs)
//   3. Walk the byte stream in 2-byte big-endian chunks
//   4. Accept chunks < kq=61445, reduce them mod q=12289
//   5. Stop after collecting 512 coefficients (or refill if rejection-heavy)
//
// SHAKE precompile ABI (0x21):
//   [0..31]   mode = 256 (uint256 BE)
//   [32..63]  outputLength (uint256 BE)
//   [64..]    data (raw bytes)
//   Returns: outputLength bytes of SHAKE-256 XOF stream
contract ZKNOX_HashToPoint_NIST_NVMpy {
    uint256 internal constant Q = 12289;
    uint256 internal constant N = 512;
    uint256 internal constant KQ = 61445;
    address constant SHAKE_PRECOMPILE = address(0x21);

    // Initial squeeze: 2048 bytes = 1024 attempts. With acceptance probability
    // p = kq/65536 ≈ 0.9376, expected accepted = 960, far above the 512 needed.
    // Probability of needing more is < 10^-50.
    uint256 internal constant INITIAL_SQUEEZE = 2048;

    function hashToPointNIST(bytes memory salt, bytes memory msgHash)
        external view returns (uint256[] memory output)
    {
        output = new uint256[](N);

        // Squeeze 2048 bytes from SHAKE-256(salt || msgHash)
        bytes memory shakeInput = abi.encodePacked(
            uint256(256),                // mode = SHAKE-256
            uint256(INITIAL_SQUEEZE),    // outputLength
            salt,                        // 40 bytes
            msgHash                      // 32 bytes
        );

        (bool ok, bytes memory xof) = SHAKE_PRECOMPILE.staticcall(shakeInput);
        require(ok, "SHAKE precompile failed");
        require(xof.length == INITIAL_SQUEEZE, "SHAKE outLen mismatch");

        // Rejection sampling: accept 16-bit BE chunks < kq, reduce mod q
        uint256 i;       // accepted coefficients count
        uint256 byteIdx; // byte position in the XOF stream
        assembly ("memory-safe") {
            let outPtr := add(output, 32)
            let xofPtr := add(xof, 32)
            let xofLen := mload(xof)

            for {} lt(i, 512) {} {
                if gt(add(byteIdx, 2), xofLen) { break }
                // Read 2 BE bytes at xof[byteIdx..byteIdx+2]
                let chunk := shr(240, mload(add(xofPtr, byteIdx)))
                byteIdx := add(byteIdx, 2)
                if lt(chunk, KQ) {
                    mstore(outPtr, mod(chunk, Q))
                    outPtr := add(outPtr, 32)
                    i := add(i, 1)
                }
            }
        }

        // Refill path: extremely unlikely (< 10^-50 probability for random
        // inputs), but adversarial inputs could theoretically trigger it.
        // We re-squeeze with double the length and replay from byteIdx.
        // Since SHAKE is a deterministic XOF, the first 2048 bytes are
        // identical, so we just need to read past byteIdx in the new stream.
        if (i < N) {
            uint256 newLen = INITIAL_SQUEEZE * 2;
            shakeInput = abi.encodePacked(
                uint256(256), uint256(newLen), salt, msgHash
            );
            (ok, xof) = SHAKE_PRECOMPILE.staticcall(shakeInput);
            require(ok, "SHAKE refill failed");
            require(xof.length == newLen, "SHAKE refill outLen mismatch");

            assembly ("memory-safe") {
                let outPtr := add(add(output, 32), mul(i, 32))
                let xofPtr := add(xof, 32)
                let xofLen := mload(xof)

                for {} lt(i, 512) {} {
                    if gt(add(byteIdx, 2), xofLen) { break }
                    let chunk := shr(240, mload(add(xofPtr, byteIdx)))
                    byteIdx := add(byteIdx, 2)
                    if lt(chunk, KQ) {
                        mstore(outPtr, mod(chunk, Q))
                        outPtr := add(outPtr, 32)
                        i := add(i, 1)
                    }
                }
            }
            require(i == N, "rejection sampling exhausted (very unlikely)");
        }
    }

    // Gas meter: cost of one full hashToPointNIST call.
    // Note: this measures via staticcall self, so it includes the calldata
    // marshalling of the (salt, msgHash) call + return decoding of uint256[].
    // Subtract a baseline self-call to get pure kernel cost.
    function gasHashToPointNIST(bytes memory salt, bytes memory msgHash)
        external view returns (uint256 g)
    {
        uint256 g0 = gasleft();
        this.hashToPointNIST(salt, msgHash);
        g = g0 - gasleft();
    }
}
