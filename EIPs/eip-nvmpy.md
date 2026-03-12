---
eip: XXXX
title: VECOP — Vectorized Modular Arithmetic
description: Precompile for elementwise modular vector operations targeting lattice-based cryptography.
author: Renaud Dubois (@rdubois-crypto), Simon Masson (@simonmasson)
discussions-to: https://ethereum-magicians.org/t/eip-xxxx-vecop-vectorized-modular-arithmetic
status: Draft
type: Standards Track
category: Core
created: 2026-03-12
---

## Abstract

This EIP introduces a precompile at address `0x20` that performs elementwise modular arithmetic on vectors of `uint32` elements. Seven operations are defined: ADD, SUB, MUL, DOT (dot product), PERMUTE, WHERE (mask-based mux), and REPEAT (element broadcast). A built-in gather/scatter mechanism controlled by bit-index parameters maps directly to NTT butterfly layers, eliminating the need for external data permutation. The precompile enables on-chain Falcon-512 NTT polynomial multiplication at approximately 87K gas (forward + inverse), compared to 891K gas in pure EVM — a 10× improvement.

## Motivation

Post-quantum cryptographic standards (NIST FIPS 203/204/205) are expected to be mandatory for government and financial applications within 5 years. Lattice-based signature schemes — Falcon (NIST round 3 alternate) and ML-DSA/Dilithium (FIPS 204) — rely on polynomial arithmetic over rings `Z_q[x]/(x^N+1)` computed via the Number Theoretic Transform (NTT).

The NTT is a sequence of 9 layers of vectorized multiply-add-subtract operations on 512-element vectors modulo a small prime (q=12289 for Falcon). In today's EVM, each modular multiply costs ~15 gas (MUL + MOD), but the loop overhead for 512 iterations dominates at ~25 gas per element (JUMPDEST + counter + conditional jump + memory access). A full Falcon NTT forward costs 427K gas in optimized pure Yul.

Existing precompiles (ecrecover, BN254, BLS12-381) provide curve-specific operations. There is no general-purpose vectorized arithmetic primitive. The closest alternative, repeated STATICCALL to a custom contract, incurs 100 gas warm call overhead per invocation — with 45 calls per NTT, this alone costs 4,500 gas.

VECOP addresses this by providing a single precompile that handles all vector arithmetic needed for NTT computation. The gather/scatter mechanism eliminates the need for separate data permutation steps, and the modular reduction is performed in hardware (Barrett reduction on AVX2-capable CPUs) rather than in EVM bytecode.

## Specification

The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT", "SHOULD", "SHOULD NOT", "RECOMMENDED", "MAY", and "OPTIONAL" in this document are to be interpreted as described in RFC 2119.

### Parameters

| Constant | Value |
|---|---|
| `VECOP_ADDRESS` | `0x0000000000000000000000000000000000000020` |
| `VECOP_BASE_GAS` | `50` |
| `VECOP_PER_ELEM_GAS` | `1` |

### Input encoding

The input to the precompile is a byte array of length `160 + 8*N` where `N` is a power of 2 and `N >= 2`. The input is structured as a 160-byte header followed by `2*N` big-endian `uint32` lane values.

| Offset | Size (bytes) | Field | Type |
|---|---|---|---|
| 0 | 32 | `opFlag` | `uint256` |
| 32 | 32 | `modulus` | `uint256` |
| 64 | 32 | `inIndexBit` | `uint256` |
| 96 | 32 | `outIndexBit` | `uint256` |
| 128 | 32 | `outSide` | `uint256` |
| 160 | `8*N` | `lanes` | `uint32[2*N]` (big-endian) |

The value `N` is derived as `(input_length - 160) / 8`. If `input_length < 168`, or `(input_length - 160)` is not a multiple of 8, or `N` is not a power of 2, the precompile MUST return an empty byte array (indicating failure).

### Operations

The `opFlag` field determines the operation. The operation is identified by the least significant byte (`opFlag & 0xFF`):

| Op | Flag byte | Mnemonic | Semantics |
|---|---|---|---|
| `0x2B` | `+` | ADD | `C[j] = (A[j] + B[j]) % mod` |
| `0x2D` | `-` | SUB | `C[j] = (A[j] + mod - B[j]) % mod` |
| `0x2A` | `*` | MUL | `C[j] = (A[j] * B[j]) % mod` |
| `0x646F742D70726F64756374` | `"dot-product"` | DOT | `C[0] = (Σ A[j]*B[j]) % mod` |
| `0x50` | `P` | PERMUTE | `C[j] = B[A[j]]`, out-of-bounds → 0 |
| `0x57` | `W` | WHERE | `C[j] = mask_bit(j) ? B[j] : A[j]` |
| `0x52` | `R` | REPEAT | `C[j] = A[(j * K) / N]` |

For any unrecognized `opFlag`, the precompile MUST return an empty byte array.

### Gather/Scatter

The `2*N` input lanes are split into two vectors A (N elements) and B (N elements) using the `inIndexBit` parameter. For each lane index `i` in `[0, 2N)`:

- If bit `inIndexBit` of `i` is 0, the lane contributes to vector A
- If bit `inIndexBit` of `i` is 1, the lane contributes to vector B

Within each vector, elements are ordered by the remaining bits of `i`. The canonical identity split uses `inIndexBit = log2(N)`, which yields `A = lanes[0..N-1]` and `B = lanes[N..2N-1]`.

Output scatter follows the same logic using `outIndexBit` and `outSide`:

- The N-element result C is written to the output side selected by `outSide` (0 or 1)
- The other side is copied from the input unchanged

This mechanism maps directly to the NTT butterfly pattern. Layer `s` of an N-point NTT uses `inIndexBit = outIndexBit = s`, and the ADD result goes to `outSide = 0` while the SUB result goes to `outSide = 1`.

### Operation-specific rules

**ADD, SUB, MUL**: If `modulus == 0`, the operation is performed without modular reduction (result is truncated to 32 bits). If `modulus > 0`, all outputs MUST be in `[0, modulus)`.

**DOT**: The scalar result is placed in `C[0]`. All other output elements `C[1..N-1]` MUST be zero. The intermediate accumulator MUST use at least 64-bit precision to avoid overflow for inputs up to `N = 1024` and element values up to `2^32 - 1`.

**PERMUTE**: `A` contains indices, `B` contains data. `C[j] = B[A[j]]` if `A[j] < N`, else `C[j] = 0`. The `modulus` field MUST be 0.

**WHERE**: The `modulus` field contains a 256-bit mask (32 bytes, big-endian). Bit `(7 - j%8)` of byte `(j/8)` selects: 1 → take from B, 0 → take from A. The mask tiles at 256 bits: for `j >= 256`, `mask_bit(j) = mask_bit(j % 256)`.

**REPEAT**: The `modulus` field contains `K`, the repeat factor. `C[j] = A[(j * K) / N]`. If `K == 0` or `K > N`, it is treated as `K = N` (identity). This operation broadcasts `K` input elements across `N` output elements.

### Output encoding

The output is `8*N` bytes: `2*N` big-endian `uint32` values. The output contains the full `2*N` lanes with the result written to the side specified by `outSide` and the other side copied from input.

### Gas cost

```
gas_cost = VECOP_BASE_GAS + N * VECOP_PER_ELEM_GAS
         = 50 + N
```

For `N = 512` (Falcon-512): `gas_cost = 562`.

This formula is calibrated conservatively against the pure Go reference implementation. Implementations using hardware acceleration (AVX2, NEON) will execute faster than this gas cost implies. A future EIP MAY revise the gas formula downward once benchmarks across diverse hardware are available.

## Rationale

### Single precompile vs. multiple precompiles

EIP-2537 (BLS12-381) defines 7 separate precompiles for curve operations. We chose a single precompile with an operation flag instead, because all VECOP operations share the same input format (header + lanes) and the same gather/scatter logic. This reduces the address space footprint and simplifies client implementation.

### Gather/scatter vs. external permutation

The NTT butterfly pattern requires accessing data at stride `2^s` in each layer. Without gather/scatter, the caller must copy data into the correct positions before each precompile call, costing approximately 25 gas per element × 512 elements = 12,800 gas per layer in EVM. The `inIndexBit`/`outIndexBit` mechanism eliminates this entirely, at negligible implementation cost (a few bitwise operations per element in the kernel).

### Big-endian encoding

EVM memory and `MSTORE`/`MLOAD` operate in big-endian. Using big-endian `uint32` encoding for lane data allows the caller to pack/unpack 8 elements per 32-byte word using only shifts and masks, avoiding byte-swap overhead.

### uint32 element size

Falcon uses `q = 12289`, which fits in 14 bits. Dilithium/ML-DSA uses `q = 8380417`, which fits in 23 bits. Both fit comfortably in `uint32`. Using `uint32` rather than `uint256` reduces memory bandwidth by 8× and aligns with SIMD register widths (8 × uint32 per AVX2 256-bit register).

### Gas formula

The linear formula `50 + N` was chosen for simplicity. The base cost (50) covers input validation and output encoding overhead. The per-element cost (1) reflects that the arithmetic kernel scales linearly with N. This is conservative relative to the ecrecover benchmark (3000 gas ≈ 47,000 ns), as VECOP MUL at N=512 completes in approximately 1,100 ns on AVX2 hardware.

## Backwards Compatibility

This EIP introduces a new precompile at a currently unused address. No existing contracts are affected. Contracts that call address `0x20` via `STATICCALL` with data not matching the expected format will receive an empty return (the precompile returns failure for invalid inputs), which is equivalent to the current behavior of calling an empty address.

## Test Cases

### ADD with identity gather (inIndexBit = outIndexBit = log2(N))

Input (N=4, 8 lanes):

```
opFlag:     0x2B (ADD)
modulus:    12289
inIndexBit: 2
outIndexBit: 2
outSide:    0
lanes:      [1, 2, 3, 4, 10, 20, 30, 40]
```

Expected output lanes: `[11, 22, 33, 44, 10, 20, 30, 40]` (ADD result in side 0, side 1 unchanged).

### SUB with modular reduction

Input (N=4):

```
opFlag:     0x2D (SUB)
modulus:    12289
inIndexBit: 2
outIndexBit: 2
outSide:    0
lanes:      [1, 2, 3, 4, 10, 20, 30, 40]
```

Expected output: `[12280, 12271, 12262, 12253, 10, 20, 30, 40]` (since `1 - 10 + 12289 = 12280`).

### MUL

Input (N=4):

```
opFlag:     0x2A (MUL)
modulus:    12289
inIndexBit: 2
outIndexBit: 2
outSide:    0
lanes:      [100, 200, 300, 400, 50, 60, 70, 80]
```

Expected output: `[5000, 12000, 8711, 7711, 50, 60, 70, 80]` (since `300*70 = 21000, 21000 % 12289 = 8711`).

### DOT product

Input (N=4):

```
opFlag:     "dot-product" (0x646F742D70726F64756374)
modulus:    12289
inIndexBit: 2
outIndexBit: 2
outSide:    0
lanes:      [1, 2, 3, 4, 5, 6, 7, 8]
```

Expected output side 0: `[70, 0, 0, 0]` (since `1*5 + 2*6 + 3*7 + 4*8 = 70`).

### WHERE (mask-based selection)

Input (N=4):

```
opFlag:     0x57 (WHERE)
modulus:    0x000000000000000000000000000000000000000000000000000000000000000F
            (mask = ...00001111 → bits 0-3 set → first 4 elements from B)
inIndexBit: 2
outIndexBit: 2
outSide:    0
lanes:      [1, 2, 3, 4, 100, 200, 300, 400]
```

Expected output: `[100, 200, 300, 400, 100, 200, 300, 400]` (all mask bits set → take B).

### REPEAT

Input (N=8, K=2):

```
opFlag:     0x52 (REPEAT)
modulus:    2 (K)
inIndexBit: 3
outIndexBit: 3
outSide:    0
lanes:      [42, 99, 0, 0, 0, 0, 0, 0,  0, 0, 0, 0, 0, 0, 0, 0]
```

Expected output side 0: `[42, 42, 42, 42, 99, 99, 99, 99]` (2 elements broadcast to 8).

## Reference Implementation

A reference implementation is provided in the NVMpy repository:

- Pure Go kernel: `precompile/contracts_vecop.go`
- AVX2 kernel (C): `precompile/precompile_fast.c`
- Solidity NTT (precompile path): `solidity/src/FalconNTT_Fwd.sol`
- Pure Yul NTT (opcode path): `solidity2/src/FalconNTT_Fwd_Opcode.yul`

Measured gas costs for Falcon-512 NTT on i7-1370P:

| Operation | Gas (precompile) | Gas (pure Yul, no precompile) |
|---|---|---|
| NTT forward | 42,032 | 427,040 |
| NTT inverse | 44,790 | 463,695 |
| Roundtrip | 86,822 | 890,735 |

## Security Considerations

### Modular arithmetic correctness

Implementations MUST produce correct modular results for all valid inputs. For moduli up to `2^32 - 1`, intermediate products `A[j] * B[j]` can reach `(2^32 - 1)^2 ≈ 1.8 × 10^19`, which fits in a 64-bit unsigned integer. Implementations using Barrett or Montgomery reduction MUST validate correctness against the reference implementation for all supported moduli.

### Side-channel resistance

This EIP does not require constant-time execution. The precompile operates on public data (polynomial coefficients) in the NTT use case. Signature schemes using VECOP (e.g., Falcon) must ensure that secret-dependent operations (key generation, signing) are not performed via the precompile, as EVM execution is inherently public.

### Denial of service

The maximum input size is bounded by the gas cost: at `50 + N` gas per call, an attacker cannot invoke the precompile with large N without paying proportional gas. The maximum practical N is 1024 (Falcon-1024), costing 1074 gas per call.

### Out-of-bounds access

The PERMUTE operation accesses `B[A[j]]`. Implementations MUST check that `A[j] < N` and return 0 for out-of-bounds indices. No memory outside the input lanes may be accessed.

## Copyright

Copyright and related rights waived via [CC0](../LICENSE.md).
