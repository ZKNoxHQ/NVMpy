---
eip: XXXX
title: NVMpy — Numeric Vector Modular Processing
description: Precompile for elementwise modular vector operations targeting lattice-based cryptography.
author:
  Vitalik Buterin (@vbuterin),
  Renaud Dubois (@rdubois-crypto),
  Simon Masson (@simonmasson)
discussions-to:
  https://ethereum-magicians.org/t/eip-xxxx-nvmpy-numeric-vector-modular-processing
status:
  Draft
type: Standards Track
category: Core
created: 2026-03-12
---

**THIS IS AN EARLY DRAFT UNDER ACTIVE EXPERIMENTATION. SPECIFICATION, GAS COSTS, AND ABI ARE SUBJECT TO CHANGE.**

## Abstract

This EIP introduces a precompile at address `0x20` that performs elementwise modular arithmetic on vectors of `uint32` elements.
Nine operations are defined: ADD, SUB, MUL, DOT (dot product), PERMUTE, WHERE (mask-based mux), REPEAT (element stretch), RESHAPE (2D transpose), and STACK (block interleave).
A built-in gather mechanism controlled by a bit-index parameter maps directly to NTT butterfly layers, eliminating the need for external data permutation.
The precompile enables on-chain Falcon-512 NTT polynomial multiplication at approximately 39K gas (forward + inverse), compared to 891K gas in pure EVM — a 23× improvement.

## Motivation

Post-quantum cryptographic standards (NIST FIPS 203/204/205) are expected to be mandatory for government and financial applications within 5 years.
Lattice-based signature schemes — Falcon (NIST round 3 alternate) and ML-DSA/Dilithium (FIPS 204) — rely on polynomial arithmetic over rings `Z_q[x]/(x^N+1)` computed via the Number Theoretic Transform (NTT).

The NTT is a sequence of 9 layers of vectorized multiply-add-subtract operations on 512-element vectors modulo a small prime (q=12289 for Falcon).
In today's EVM, each modular multiply costs ~15 gas (MUL + MOD), but the loop overhead for 512 iterations dominates at ~25 gas per element (JUMPDEST + counter + conditional jump + memory access).
A full Falcon NTT forward costs 427K gas in optimized pure Yul.

Existing precompiles (ecrecover, BN254, BLS12-381) provide curve-specific operations.
There is no general-purpose vectorized arithmetic primitive.

NVMpy addresses this by providing a single precompile that handles all vector arithmetic needed for NTT computation.
The gather mechanism eliminates the need for separate data permutation steps, and the modular reduction is performed in hardware (Barrett reduction on AVX2-capable CPUs) rather than in EVM bytecode.

## Specification

The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT", "SHOULD", "SHOULD NOT", "RECOMMENDED", "MAY", and "OPTIONAL" in this document are to be interpreted as described in RFC 2119.

### Parameters

| Constant | Value |
|---|---|
| `NVMPY_ADDRESS` | `0x0000000000000000000000000000000000000020` |
| `NVMPY_BASE_GAS` | `50` |
| `NVMPY_PER_ELEM_GAS` | `1` |

### Input encoding

The input to the precompile is a byte array of length `128 + 8*N` where `N` is a power of 2 and `N >= 2`.
The input is structured as a 128-byte header followed by `2*N` big-endian `uint32` lane values.

| Offset | Size (bytes) | Field | Type | Comment |
|---|---|---|---|---|
| 0 | 32 | `opFlag` | `uint256` | Operation selector (see Operations table) |
| 32 | 32 | `modulus/parameter` | `uint256` | Interpretation depends on operation (see below) |
| 64 | 32 | `inIndexBit` | `uint256` | Bit position for input gather |
| 96 | 32 | `outIndexBit` | `uint256` | Bit position for output permutation |

The lane data starts at offset 128 and contains `2*N` big-endian `uint32` values.
The value `N` is derived as `(input_length - 128) / 8`.
If `input_length < 136`, or `(input_length - 128)` is not a multiple of 8, or `N` is not a power of 2, the precompile MUST return an empty byte array (indicating failure).

### Operations

The `opFlag` field determines the operation.
The operation is identified by the least significant byte (`opFlag & 0xFF`):

| Op | Flag byte | Mnemonic | Semantics |
|---|---|---|---|
| `0x2B` | `+` | ADD | `C[j] = (A[j] + B[j]) % mod` |
| `0x2D` | `-` | SUB | `C[j] = (A[j] + mod - B[j]) % mod` |
| `0x2A` | `*` | MUL | `C[j] = (A[j] * B[j]) % mod` |
| `0x2E` | `.` | DOT | `C[0] = (Σ A[j]*B[j]) % mod` |
| `0x50` | `P` | PERMUTE | `C[j] = B[A[j]]`, out-of-bounds → 0 |
| `0x57` | `W` | WHERE | `C[j] = mask_bit(j) ? B[j] : A[j]` |
| `0x52` | `R` | REPEAT | `C[j] = A[(j * K) / N]` |
| `0x48` | `H` | RESHAPE | `C[j] = A[(j % K) * (N/K) + j/K]` |
| `0x54` | `T` | STACK | block interleave (see below) |

For any unrecognized `opFlag`, the precompile MUST return an empty byte array.

### Field interpretation per operation

The `modulus/parameter` field has different semantics depending on the operation:

| Operation | `modulus/parameter` | Comment |
|---|---|---|
| ADD | Modulus for reduction. 0 = no reduction. | Standard modular arithmetic |
| SUB | Modulus for reduction. 0 = no reduction. | `C[j] = (A[j] + mod - B[j]) % mod` |
| MUL | Modulus for reduction. 0 = no reduction. | 64-bit intermediate, then reduce |
| DOT | Modulus for reduction. 0 = no reduction. | Accumulator ≥ 64-bit |
| PERMUTE | MUST be 0. | Index-based lookup |
| WHERE | Raw 256-bit mask (32 bytes, big-endian). | NOT an integer modulus |
| REPEAT | K, the repeat factor. | Stretch K elements to N positions |
| RESHAPE | K, the row count. | 2D transpose: `reshape(K, N/K).T.ravel()` |
| STACK | `K \| (block << 16)`. | Block interleave (see below) |

### Gather

The `2*N` input lanes are split into two vectors A (N elements) and B (N elements) using the `inIndexBit` parameter.
For each lane index `i` in `[0, 2N)`:

- If bit `inIndexBit` of `i` is 0, the lane contributes to vector A
- If bit `inIndexBit` of `i` is 1, the lane contributes to vector B

Within each vector, elements are ordered by the remaining bits of `i`.
The canonical identity split uses `inIndexBit = log2(N)`, which yields `A = lanes[0..N-1]` and `B = lanes[N..2N-1]`.

This mechanism maps directly to the NTT butterfly pattern.
Layer `s` of an N-point NTT uses `inIndexBit = s` to split data into even and odd butterfly halves — equivalent to `numpy.reshape(groups, m)` followed by column slicing.

### Output encoding and permutation

The output is `4*N` bytes: `N` big-endian `uint32` values — the result vector C, permuted by `outIndexBit`.

When `inIndexBit == outIndexBit`, the output permutation is the identity: `out[j] = C[j]`.
This is the common case for all NTT operations.

### Operation-specific rules

**ADD, SUB, MUL**:
If `modulus/parameter == 0`, the operation is performed without modular reduction (result is truncated to 32 bits).
If `modulus/parameter > 0`, all outputs MUST be in `[0, modulus)`.

**DOT**:
The scalar result is placed in `C[0]`.
All other output elements `C[1..N-1]` MUST be zero.
The intermediate accumulator MUST use at least 64-bit precision to avoid overflow for inputs up to `N = 1024` and element values up to `2^32 - 1`.

**PERMUTE**:
`A` contains indices, `B` contains data.
`C[j] = B[A[j]]` if `A[j] < N`, else `C[j] = 0`.
The `modulus/parameter` field MUST be 0.

**WHERE**:
The `modulus/parameter` field is reinterpreted as a 256-bit mask (32 bytes, big-endian).
Bit `(7 - j%8)` of byte `(j/8)` selects: 1 → take from B, 0 → take from A.
The mask tiles at 256 bits: for `j >= 256`, `mask_bit(j) = mask_bit(j % 256)`.

**REPEAT**:
The `modulus/parameter` field contains `K`, the repeat factor.
`C[j] = A[(j * K) / N]`.
If `K == 0` or `K > N`, it is treated as `K = N` (identity).
This operation is equivalent to `numpy.repeat(A[:K], N//K)` — each of K input elements is stretched to fill `N/K` consecutive output positions.

**RESHAPE**:
The `modulus/parameter` field contains `K`, the row count.
`C[j] = A[(j % K) * (N/K) + j/K]`.
If `K < 2` or `K > N` or `N % K != 0`, it is treated as identity.
This operation is equivalent to `numpy.reshape(K, N//K).T.ravel()` — a 2D matrix transpose.
RESHAPE is the special case of STACK with `block = 1`.

**STACK**:
The `modulus/parameter` field encodes two values: `K` in the lower 16 bits and `block` in the upper 16 bits (`K | (block << 16)`).
`C[j] = A[(j/block % K) * (N/K) + (j/(K*block)) * block + j % block]`.
If `K < 2` or `block < 1` or `N % (K*block) != 0`, defaults to `K=2, block=1`.
This operation is equivalent to `numpy.stack([lo, hi], axis=1)` — in numpy, `lo` and `hi` carry their shape from a prior `reshape` and `stack` infers the block size implicitly. In the precompile, data is always flat, so the block size is passed explicitly via `K | (block << 16)` in the `modulus/parameter` field.
In the NTT butterfly, STACK(K=2, block=2^s) merges the ADD and SUB outputs back into the flat data vector.

### Gas cost

```
gas_cost = NVMPY_BASE_GAS + N * NVMPY_PER_ELEM_GAS
         = 50 + N
```

For `N = 512` (Falcon-512): `gas_cost = 562`.

This formula is a conservative default.
Implementations SHOULD calibrate gas costs against a reference benchmark (e.g., ecrecover at 3000 gas) to reflect actual hardware performance.

The following table shows calibrated gas costs measured on an i7-1370P (AVX2), anchored to ecrecover at 3000 gas:

| Op | N=4 | N=8 | N=16 | N=32 | N=64 | N=128 | N=256 | N=512 | N=1024 |
|---|---|---|---|---|---|---|---|---|---|
| ADD | 20 | 20 | 21 | 22 | 24 | 29 | 37 | 58 | 92 |
| SUB | 19 | 20 | 20 | 21 | 23 | 30 | 38 | 59 | 93 |
| MUL | 20 | 20 | 21 | 22 | 24 | 29 | 37 | 58 | 92 |
| DOT | 20 | 20 | 21 | 22 | 24 | 29 | 37 | 58 | 92 |
| PERMUTE | 20 | 20 | 21 | 22 | 24 | 30 | 38 | 60 | 97 |
| WHERE | 20 | 20 | 21 | 22 | 24 | 29 | 37 | 58 | 92 |
| REPEAT | 20 | 20 | 21 | 22 | 24 | 29 | 37 | 58 | 92 |
| RESHAPE | 20 | 20 | 21 | 22 | 24 | 29 | 37 | 58 | 92 |
| STACK | 20 | 20 | 21 | 22 | 24 | 29 | 37 | 58 | 92 |

A future EIP revision MAY adopt hardware-calibrated gas costs once cross-platform benchmarks are available.

## Rationale

### Single precompile vs. multiple precompiles

EIP-2537 (BLS12-381) defines 7 separate precompiles for curve operations.
We chose a single precompile with an operation flag instead, because all NVMpy operations share the same input format (header + lanes) and the same gather logic.
This reduces the address space footprint and simplifies client implementation.

### N-element output

The precompile takes `2*N` input elements (two vectors A and B) and produces `N` output elements (the result vector C).
This is a deliberate asymmetry: the caller provides both operands and receives only the result.
The caller is responsible for placing the result at the correct memory offset and assembling multiple results when needed (e.g., merging ADD and SUB outputs in the NTT butterfly via the STACK operation).

### Numpy-aligned operations

The operations are designed to mirror standard numpy array operations:

- `REPEAT(K)` = `numpy.repeat(A[:K], N//K)` — element stretch
- `RESHAPE(K)` = `A.reshape(K, N//K).T.ravel()` — 2D matrix transpose
- `STACK(K, block)` = `np.stack([lo, hi], axis=1)` — block interleave (dimensions passed explicitly since precompile data is flat)
- `ADD/SUB` with `inIndexBit = s` = operate on `A.reshape(groups, m)[:, :half]` and `[:, half:]` — implicit matrix view

This correspondence makes it straightforward to prototype algorithms in numpy and translate them to precompile calls.

### Gather vs. external permutation

The NTT butterfly pattern requires accessing data at stride `2^s` in each layer.
Without gather, the caller must copy data into the correct positions before each precompile call, costing approximately 25 gas per element × 512 elements = 12,800 gas per layer in EVM.
The `inIndexBit` mechanism eliminates this entirely, at negligible implementation cost (a few bitwise operations per element in the kernel).

### Precompile vs. new opcode

A native EVM opcode (operating directly on caller memory) would eliminate the `staticcall` overhead and the 128-byte header construction that together account for a significant fraction of the measured NTT gas cost.
However, introducing a new opcode requires changes to the EVM instruction set, the jump table, and all client implementations.
A precompile can be deployed as a simple contract registration with no changes to the EVM execution engine.
The precompile path is therefore proposed as the initial standardization vehicle, with a future companion EIP for an opcode variant if the gas savings justify the additional implementation complexity.

### Big-endian encoding

EVM memory and `MSTORE`/`MLOAD` operate in big-endian.
Using big-endian `uint32` encoding for lane data allows the caller to pack/unpack 8 elements per 32-byte word using only shifts and masks, avoiding byte-swap overhead.

### uint32 element size

Falcon uses `q = 12289`, which fits in 14 bits.
Dilithium/ML-DSA uses `q = 8380417`, which fits in 23 bits.
Both fit comfortably in `uint32`.
Using `uint32` rather than `uint256` reduces memory bandwidth by 8× and aligns with SIMD register widths (8 × uint32 per AVX2 256-bit register).

### Gas formula

The linear formula `50 + N` was chosen as a conservative default.
The base cost (50) covers input validation and output encoding overhead.
The per-element cost (1) reflects that the arithmetic kernel scales linearly with N.

Calibration against ecrecover (3000 gas ≈ 55,000 ns on i7-1370P) shows that the actual AVX2 kernel cost for MUL at N=512 is approximately 60 gas — an order of magnitude below the default formula.
The conservative default ensures that even software-only implementations (no SIMD) remain profitable to execute.

### Twiddle factor management

NTT computation requires per-layer twiddle factors (roots of unity).
Rather than embedding these in the precompile, NVMpy provides the REPEAT operation to construct twiddle vectors from compact representations stored in Solidity `bytes constant` data.
For the largest layer (s=0, 512 twiddle pairs), twiddle data is loaded via `mcopy` (EIP-5656) at ~195 gas — far cheaper than the ~768 gas that 64 individual `mstore` calls would cost.
All 9 layers of twiddle data (4,128 bytes total) fit in a single `bytes constant`, with per-layer offsets computed from packed lookup constants at runtime.

## Backwards Compatibility

This EIP introduces a new precompile at a currently unused address.
No existing contracts are affected.
Contracts that call address `0x20` via `STATICCALL` with data not matching the expected format will receive an empty return (the precompile returns failure for invalid inputs), which is equivalent to the current behavior of calling an empty address.

## Test Cases

### ADD

Input (N=4, 8 lanes):

```
opFlag:             0x2B (ADD)
modulus/parameter:  100
inIndexBit:         2
outIndexBit:        2
lanes:              [1, 2, 3, 4, 10, 20, 30, 40]
```

Expected output (4 elements): `[11, 22, 33, 44]`.

### SUB with modular reduction

Input (N=4):

```
opFlag:             0x2D (SUB)
modulus/parameter:  12289
inIndexBit:         2
outIndexBit:        2
lanes:              [1, 2, 3, 4, 10, 20, 30, 40]
```

Expected output: `[12280, 12271, 12262, 12253]`.

### REPEAT

Input (N=8, K=2):

```
opFlag:             0x52 (REPEAT)
modulus/parameter:  2
inIndexBit:         3
outIndexBit:        3
lanes:              [42, 99, 0, 0, 0, 0, 0, 0,  0, 0, 0, 0, 0, 0, 0, 0]
```

Expected output: `[42, 42, 42, 42, 99, 99, 99, 99]`.

### STACK (block interleave)

Input (N=8, K=2, block=2):

```
opFlag:             0x54 (STACK)
modulus/parameter:  0x00020002 (K=2, block=2)
inIndexBit:         3
outIndexBit:        3
lanes:              [10, 20, 30, 40,  100, 200, 300, 400,  0,0,0,0,0,0,0,0]
```

Expected output: `[10, 20, 100, 200, 30, 40, 300, 400]` (pairs interleaved).

### NTT roundtrip

A full Falcon-512 NTT roundtrip test is provided in the reference implementation.
It verifies `INTT(NTT(a)) == a` for 10 random polynomials over `Z_12289[x]/(x^512+1)`.
Each NTT layer consists of 5 precompile calls: REPEAT, MUL, ADD, SUB, STACK.

## Reference Implementation

A reference implementation is provided in the NVMpy repository:

- Pure Go kernel: `precompile/contracts_vecop.go` — 9 operations, gather, N-element output
- AVX2 kernel (C): `precompile/precompile_fast.c` — SIMD-accelerated via `vecop_simple()`
- Standalone C test: `precompile/nvmpy_ntt_test.c` — 8 algebraic tests, compiles independently
- Go NTT test: `precompile/contracts_vecop_ntt_test.go` — 10-seed roundtrip via precompile byte interface
- Solidity NTT contracts: `solidity/src/FalconNTT_Fwd.sol`, `FalconNTT_Inv.sol`
- Integration tests: `test_precompile.sh`, `test_compare.sh`

### NTT pseudocode (5 precompile calls per layer)

```
for layer = 0..8:
    s = 8 - layer
    block = 2^s
    K = 2^(layer+1)

    twiddles = REPEAT([compact_tw | padding], K=K, inBit=9)
    products = MUL([data | twiddles], mod=Q, inBit=9)
    sums     = ADD(products, mod=Q, inBit=s)
    diffs    = SUB(products, mod=Q, inBit=s)
    data     = STACK([sums | diffs], K=2, block=block, inBit=9)
```

### Falcon-512 NTT gas costs

**CPU**: i7-1370P, calibrated gas table (AVX2, anchored to ecrecover at 3000 gas)

| Implementation | Forward | Inverse | Roundtrip | vs Pure Yul |
|---|---|---|---|---|
| Pure Yul (reference) | 427,040 | 463,695 | 890,735 | 1.0× |
| **NVMpy precompile** | **19,250** | **20,004** | **39,254** | **22.7×** |

## Security Considerations

### Modular arithmetic correctness

Implementations MUST produce correct modular results for all valid inputs.
For moduli up to `2^32 - 1`, intermediate products `A[j] * B[j]` can reach `(2^32 - 1)^2 ≈ 1.8 × 10^19`, which fits in a 64-bit unsigned integer.
Implementations using Barrett or Montgomery reduction MUST validate correctness against the reference implementation for all supported moduli.

### Denial of service

The maximum input size is bounded by the gas cost: at `50 + N` gas per call, an attacker cannot invoke the precompile with large N without paying proportional gas.
The maximum practical N is 1024 (Falcon-1024), costing 1074 gas per call.

### Out-of-bounds access

The PERMUTE operation accesses `B[A[j]]`.
Implementations MUST check that `A[j] < N` and return 0 for out-of-bounds indices.
No memory outside the input lanes may be accessed.

## Copyright

Copyright and related rights waived via [CC0](../LICENSE.md).
