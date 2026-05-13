---
eip: YYYY
title: Precompile for SHAKE-256
description: Add a precompile for the SHAKE-256 extendable-output function defined in FIPS 202.
author: Renaud Dubois (@rdubois-crypto), Simon Masson (@simonmasson)
discussions-to: https://ethereum-magicians.org/t/eip-yyyy-shake-256-precompile
status: Draft
type: Standards Track
category: Core
created: 2026-03-12
---

## Abstract

Add a precompile at address `0x21` implementing SHAKE-256, the extendable-output function (XOF) standardized in NIST FIPS 202. The precompile accepts arbitrary-length input, a requested output length, and returns the corresponding SHAKE-256 output. Gas cost follows the SHA-256 precompile model with an additional term proportional to output length. This primitive is required for on-chain verification of post-quantum signatures (Falcon, ML-DSA, SLH-DSA).

## Motivation

Post-quantum signature schemes standardized by NIST rely on SHAKE-256 as a core building block:

- **Falcon** (NIST PQC round 3 alternate) uses `SHAKE-256(nonce || message)` to produce a variable-length byte stream (~2KB) for hash-to-point rejection sampling. A single XOF call is needed per signature verification.
- **ML-DSA / Dilithium** (FIPS 204) uses SHAKE-256 for matrix expansion (`ExpandA`), secret vector expansion (`ExpandS`), challenge generation (`SampleInBall`), and hint computation.
- **SLH-DSA / SPHINCS+** (FIPS 205) uses SHAKE-256 for tree hashing and WOTS+ chain computation.

The EVM currently provides Keccak-256 as a native opcode (`SHA3`, 30 + 6 gas per word) and SHA-256 as a precompile at address `0x02` (60 + 12 gas per word). Neither supports extendable output. Keccak-256 also cannot substitute for SHAKE-256 because the domain separation padding differs (`0x01` for Keccak-256 vs `0x1F` for SHAKE-256).

Implementing Keccak-f[1600] in EVM bytecode costs approximately 50,000 gas per permutation call. A Falcon hash-to-point operation requires ~16 permutation calls, totaling ~800,000 gas in pure EVM. With the proposed precompile, the same operation costs ~1,800 gas — a 440x reduction.

## Specification

The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT", "SHOULD", "SHOULD NOT", "RECOMMENDED", "MAY", and "OPTIONAL" in this document are to be interpreted as described in RFC 2119.

### Constants

| Name | Value |
|---|---|
| `SHAKE256_ADDRESS` | `0x0000000000000000000000000000000000000021` |
| `BASE_GAS` | `60` |
| `WORD_GAS` | `12` |
| `MAX_OUTPUT_LENGTH` | `65536` |

### Input

The input is a byte string of length at least 64:

| Byte range | Field | Encoding | Description |
|---|---|---|---|
| `[0, 32)` | `mode` | big-endian `uint256` | MUST be `256` |
| `[32, 64)` | `outputLength` | big-endian `uint256` | Desired output length in bytes |
| `[64, input.length)` | `data` | raw bytes | Message to hash (may be empty) |

If any of the following conditions hold, the precompile MUST return an empty byte string (zero-length output) to signal failure:

- `input.length < 64`
- `mode != 256`
- `outputLength == 0`
- `outputLength > MAX_OUTPUT_LENGTH`

### Output

On success, the precompile returns exactly `outputLength` bytes equal to the first `outputLength` bytes of SHAKE-256(data), as specified in FIPS 202, Section 6.2.

SHAKE-256 is defined as:

```
SHAKE-256(M, d) = SPONGE[KECCAK-f[1600], pad10*1, 136](M || 0x1F, d)
```

The rate is 136 bytes (1088 bits) and the capacity is 64 bytes (512 bits). The padding appends byte `0x1F` after the message and sets bit 7 of the last byte in the rate block. `d` is the output length in bits.

Implementations MUST satisfy the XOF prefix property: for any message M and lengths a < b, the first a bytes of SHAKE-256(M, b) MUST equal SHAKE-256(M, a).

### Gas

```
gas = BASE_GAS + WORD_GAS * (input_words + output_words)
    = 60 + 12 * (ceil((input.length - 64) / 32) + ceil(outputLength / 32))
```

This mirrors the SHA-256 precompile (address `0x02`, gas = 60 + 12 * input_words) with an added output term. The output term is necessary because SHAKE-256 is an XOF: producing long output requires additional Keccak-f[1600] permutation calls proportional to `ceil(outputLength / 136)`.

| Use case | `data` length | `outputLength` | Keccak-f calls | Gas |
|---|---|---|---|---|
| Short hash | 64 | 32 | 2 | 96 |
| Falcon hash-to-point | 40 | 2048 | 17 | 852 |
| Falcon SamplerZ | 40 | 10240 | 77 | 3,924 |

The gas formula is calibrated conservatively against the ecrecover precompile (3000 gas, ~47,000 ns on i7-1370P). At the resulting anchor rate of 1 gas = 15.7 ns:

| Configuration | Measured (ns) | Gas charged | Implied ns/gas | Ratio to anchor |
|---|---|---|---|---|
| 64B → 32B | 862 | 96 | 9.0 | 1.7× under |
| 40B → 2048B | 8,443 | 852 | 9.9 | 1.6× under |
| 40B → 10240B | 40,073 | 3,924 | 10.2 | 1.5× under |

The precompile is consistently ~1.5-1.7× under-priced relative to ecrecover. This is comparable to the SHA-256 precompile, which exhibits similar under-pricing on modern hardware. A future EIP MAY adjust the gas constants.

### Mode field

The `mode` field currently accepts only the value `256`. It is reserved for future extension to support additional Keccak-based XOFs (e.g., SHAKE-128, cSHAKE-256) at the same precompile address without consuming additional precompile address space. Unsupported mode values MUST cause the precompile to return an empty byte string.

## Rationale

### Precompile vs opcode

SHAKE-256 produces variable-length output. The precompile model (STATICCALL with returndatasize/returndatacopy) handles this naturally. A new opcode would require defining a convention for writing variable-length data to memory, which has no precedent in the EVM instruction set.

The warm STATICCALL overhead (100 gas, EIP-2929) is acceptable: Falcon verification needs only one SHAKE-256 call. For SHA-256-like workloads (short input, short output), the overhead is proportionally larger but still small in absolute terms.

### Relationship to existing hash primitives

SHAKE-256 shares the Keccak-f[1600] permutation with the EVM's native `SHA3` opcode (Keccak-256). The only differences are the domain separation byte (`0x1F` vs `0x01`) and the output mode (XOF vs fixed 32 bytes). Client implementations can reuse their existing assembly-optimized Keccak-f code. The `golang.org/x/crypto/sha3` package used by geth already provides `NewShake256()` with the same optimized permutation.

### Gas formula

The per-word cost of 12 gas matches SHA-256. The base cost of 60 gas covers input validation and initialization. The output term `12 * ceil(outputLength / 32)` reflects the cost of the squeeze phase, where each 136 bytes of output requires one Keccak-f permutation call. This is a coarser granularity than per-permutation pricing but simpler to implement and consistent with the SHA-256 model.

### Address selection

Address `0x21` is adjacent to `0x20` (VECOP, a companion precompile for vectorized modular arithmetic). Grouping post-quantum cryptography primitives in adjacent addresses provides a clean namespace.

### Maximum output length

The 65536-byte limit bounds worst-case computation to ~482 Keccak-f calls, costing 24,648 gas. This is well below the block gas limit and proportional to the computation performed.

## Backwards Compatibility

Address `0x21` is currently unused. Contracts calling this address today receive empty return data. After activation, they will receive SHAKE-256 output for valid inputs or empty return data for invalid inputs. This is compatible with existing behavior since empty return data already signals failure.

## Test Cases

Test vectors are from NIST FIPS 202. Hex strings represent the expected output bytes.

### Empty message

```
SHAKE-256("", 32):
  46b9dd2b0ba88d13233b3feb743eeb243fcd52ea62b81b82b50c27646ed5762f

SHAKE-256("", 64):
  46b9dd2b0ba88d13233b3feb743eeb243fcd52ea62b81b82b50c27646ed5762f
  d75dc4ddd8c0f200cb05019d67b592f6fc821c49479ab48640292eacb3b7c4be
```

### Short message ("abc")

```
SHAKE-256("abc", 32):
  483366601360a8771c6863080cc4114d8db44530f8f1e1ee4f94ea37e78b5739

SHAKE-256("abc", 64):
  483366601360a8771c6863080cc4114d8db44530f8f1e1ee4f94ea37e78b5739
  d5a15bef186a5386c75744c0527e1faa9f8726e462a12a4feb06bd8801e751e4
```

### 448-bit message

```
Input: "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq" (56 bytes)

SHAKE-256(input, 32):
  4d8c2dd2435a0128eefbb8c36f6f87133a7911e18d979ee1ae6be5d4fd2e3329
```

### 896-bit message

```
Input: "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmn
        hijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu" (112 bytes)

SHAKE-256(input, 64):
  98be04516c04cc73593fef3ed0352ea9f6443942d6950e29a372a681c3deaf45
  35423709b02843948684e029010badcc0acd8303fc85fdad3eabf4f78cae1656
```

### XOF prefix consistency

For all messages M and lengths a < b:

```
SHAKE-256(M, a) == SHAKE-256(M, b)[0:a]
```

### Error cases

All of the following inputs MUST produce empty return data:

- `mode = 128` (unsupported)
- `mode = 0` (unsupported)
- `outputLength = 0`
- `outputLength = 70000` (exceeds maximum)
- `input.length = 32` (shorter than 64-byte header)

## Reference Implementation

The reference implementation is in the NVMpy repository (`SHAKE/` directory):

- `contracts_shake.go`: Go precompile delegating to `golang.org/x/crypto/sha3.NewShake256()`
- `contracts_shake_test.go`: Go tests (9 tests, 15 benchmarks) verifying all vectors above and cross-checking against the `x/crypto/sha3` library
- `shake_ref.c`: Portable C reference (Keccak-f[1600] + SHAKE-256 sponge)
- `shake_avx2.c`: AVX2-accelerated Keccak-f[1600]
- `solidity/src/ShakeTest.sol`: On-chain tests verifying NIST vectors via STATICCALL

Measured on-chain gas (geth --dev, i7-1370P):

| Configuration | Gas (measured) | Gas (RequiredGas only) |
|---|---|---|
| SHAKE-256(64B → 32B) | 680 | 96 |
| SHAKE-256(40B → 2048B) | 1,816 | 852 |
| SHAKE-256(40B → 10240B) | 6,629 | 3,924 |

The difference between measured gas and RequiredGas is EVM overhead: warm STATICCALL (100), memory expansion, and returndata copy.

## Security Considerations

### Correctness

Implementations MUST produce output identical to the NIST FIPS 202 specification for all valid inputs. The test vectors cover empty input, short input, inputs spanning multiple rate blocks (>136 bytes), and outputs requiring multiple squeeze iterations.

### Domain separation

SHAKE-256 uses padding byte `0x1F`, distinct from Keccak-256 (`0x01`), SHA3-256 (`0x06`), and RawSHAKE-256 (`0x07`). A SHAKE-256 output can never collide with a Keccak-256 hash of the same message. This prevents cross-protocol attacks between the precompile and the EVM's native `SHA3` opcode.

### Side-channel resistance

Constant-time execution is not required. In the primary use case (Falcon verification), the SHAKE-256 input is public data (nonce + message). Secret-dependent operations (key generation, signing) SHOULD NOT be performed via this precompile, as EVM execution traces are publicly observable.

### Denial of service

The maximum output length (65536 bytes) bounds computation to ~482 Keccak-f calls. At the charged gas rate, this costs 24,648 gas — proportional to the work performed and well within normal transaction gas budgets.

## Copyright

Copyright and related rights waived via [CC0](../LICENSE.md).
