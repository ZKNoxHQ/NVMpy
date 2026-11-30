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
The precompile computes a Falcon-512 forward plus inverse NTT for 44,651 gas with the calibrated gas table (43 calls per transform), against 890,735 gas in pure Yul. In complete verifiers where only the polynomial arithmetic goes through the precompile, it removes 16 to 21 % of the gas of Falcon-512/1024 and 43 to 54 % of the gas of ML-DSA-44/65/87.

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
| `NVMPY_MAX_LOG_N` | `16` |
| `NVMPY_INVALID_GAS` | `50` |

### Input encoding

The input to the precompile is a byte array of length `96 + 8*N` where `N` is a power of 2 and `1 <= N <= 2^NVMPY_MAX_LOG_N`.
The input is structured as a 96-byte header followed by `2*N` big-endian `uint32` lane values.

| Offset | Size (bytes) | Field | Type | Comment |
|---|---|---|---|---|
| 0 | 32 | `opFlag` | `uint256` | Operation selector (see Operations table) |
| 32 | 32 | `modulus/parameter` | `uint256` | Interpretation depends on operation (see below) |
| 64 | 32 | `inIndexBit` | `uint256` | Bit position for input gather |

The lane data starts at offset 96 and contains `2*N` big-endian `uint32` values.
The value `N` is derived as `(input_length - 96) / 8`.
The input is valid if and only if all of the following hold:

1. `input_length >= 104` and `(input_length - 96)` is a multiple of 8;
2. `N` is a power of 2 and `N <= 2^NVMPY_MAX_LOG_N`;
3. bytes 0..30 of `opFlag` are zero and byte 31 is one of the flags below;
4. `inIndexBit <= log2(N)` (as a 256-bit integer, no truncation);
5. except for WHERE, `modulus/parameter < 2^32`;
6. for PERMUTE, `modulus/parameter == 0`.

On an invalid input the precompile call fails: STATICCALL returns 0, no output is produced, and all the gas given to the call is consumed. The gas charged before execution is `NVMPY_INVALID_GAS` when conditions 1 to 3 do not hold.

### Operations

The `opFlag` field determines the operation.
The operation is identified by byte 31 of `opFlag` (bytes 0..30 MUST be zero):

| Op | Flag byte | Mnemonic | Semantics |
|---|---|---|---|
| `0x2B` | `+` | ADD | `C[j] = (A[j] + B[j]) % mod` |
| `0x2D` | `-` | SUB | `C[j] = (A[j] - B[j]) mod m` (integer difference, result in `[0, m)`) |
| `0x2A` | `*` | MUL | `C[j] = (A[j] * B[j]) % mod` |
| `0x2E` | `.` | DOT | `C[0] = (Σ A[j]*B[j]) mod m`, `C[1..N-1] = 0` |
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
| SUB | Modulus for reduction. 0 = no reduction. | `C[j] = (A[j] - B[j]) mod m` |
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

### Output encoding

The output is `4*N` bytes: `N` big-endian `uint32` values — the result vector C.
Output elements are ordered consistently with the gather used on input
(i.e. `out[j] = C[j]`, with `C[j]` being the j-th element of the result
vector computed from the gathered A and B).

### Operation-specific rules

**ADD, SUB, MUL**:
Lanes are arbitrary 32-bit values; they need not be reduced modulo `m`.
If `modulus/parameter == 0`, the result is the exact integer result modulo `2^32`.
If `modulus/parameter = m > 0`, the result is the exact integer result reduced modulo `m` into `[0, m)` (SUB takes the integer difference `A[j] - B[j]`, so `0 - (2^32 - 1)` gives `1338` modulo 12289). `m = 1` gives 0.

**DOT**:
The scalar result is placed in `C[0]`.
All other output elements `C[1..N-1]` MUST be zero.
`C[0]` is the exact sum `Σ A[j]*B[j]` reduced modulo `m`, or modulo `2^32` when `m = 0`; inputs need not be reduced.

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
gas_cost = NVMPY_GAS[op][log2(N)]                      for N <= 1024
gas_cost = NVMPY_GAS[op][10] * (N / 1024)              for N >  1024
```

`NVMPY_GAS` is a 9 × 11 table indexed by operation and `log2(N)` for `N = 1, 2, 4, ..., 1024`. Each entry prices a complete execution of the precompile (input checks, decoding, gather, kernel, encoding) on its worst-case input (`inIndexBit = 0`, unreduced lanes, modulus `2^32 - 5`, STACK on its general path). Each reference implementation is measured against ecrecover (3000 gas) in the same build, so that both sides of the ratio have the same level of optimization: the C/AVX2 kernel against ecrecover on libsecp256k1 (cgo build), the pure Go kernel against ecrecover on the pure Go secp256k1 of the client (build without cgo). The entry is the larger of the two:

```
NVMPY_GAS[op][k] = ceil(3000 * max(t_C(op, 2^k) / t_ecrecover_C, t_Go(op, 2^k) / t_ecrecover_Go))
```

Entries are non-decreasing in `N`.

<!-- gas-table:begin -->
Values of 2026-11-28 (`make calibrate`, `precompile/vecop_gas_table.go`), anchored on ecrecover with libsecp256k1 only (21,782 ns = 3000 gas on an i7-1370P), before the per-build anchoring above; `make calibrate` rewrites this block:

| Op | N=1 | N=2 | N=4 | N=8 | N=16 | N=32 | N=64 | N=128 | N=256 | N=512 | N=1024 |
|---|---|---|---|---|---|---|---|---|---|---|---|
| ADD | 10 | 11 | 11 | 12 | 13 | 17 | 28 | 50 | 95 | 181 | 355 |
| SUB | 10 | 11 | 12 | 12 | 13 | 18 | 29 | 52 | 102 | 191 | 373 |
| MUL | 10 | 11 | 11 | 13 | 15 | 19 | 28 | 51 | 95 | 183 | 357 |
| DOT | 11 | 12 | 13 | 15 | 17 | 21 | 34 | 62 | 118 | 231 | 455 |
| PERMUTE | 11 | 11 | 12 | 12 | 14 | 23 | 40 | 73 | 138 | 268 | 528 |
| WHERE | 10 | 10 | 11 | 12 | 14 | 19 | 31 | 57 | 110 | 236 | 432 |
| REPEAT | 11 | 11 | 11 | 12 | 14 | 18 | 30 | 54 | 103 | 197 | 386 |
| RESHAPE | 10 | 12 | 12 | 12 | 14 | 20 | 34 | 61 | 119 | 229 | 449 |
| STACK | 11 | 12 | 12 | 13 | 16 | 26 | 44 | 81 | 157 | 306 | 606 |
<!-- gas-table:end -->

Earlier tables: the first one timed the AVX2 kernel alone (86 gas for MUL at N=512) and left out decoding, gather and encoding, which dominate the cost of a call; the v0.2.0 table timed the complete execution of the per-lane implementation of that version (ADD at N=512: 679); up to 2026-11-28 the slower of the two implementations was converted with the libsecp256k1 ecrecover alone, which priced the pure Go kernel against C code. Since v0.3.0 the reference implementation validates the header, then decodes, gathers, computes and encodes in one pass over the big-endian input, which divides the cost of a call by 1.7 to 5 depending on the operation, without any change to this specification.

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

A native EVM opcode (operating directly on caller memory) would eliminate the `staticcall` overhead and the 96-byte header construction that together account for a significant fraction of the measured NTT gas cost.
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

The gas of a call is set by its slowest path: the per-call work (decoding `2N` lanes, gather, encoding `N` lanes) is linear in `N` and costs more than the arithmetic itself, and nodes without AVX2 run the pure Go kernel. Pricing a kernel-only benchmark of the SIMD path underprices both. The table is indexed by `log2(N)` because `N` is a power of two; the worst-case input is used because the charge cannot depend on lane values or on `inIndexBit` without reading the input twice.

### Twiddle factor management

NTT computation requires per-layer twiddle factors (roots of unity).
Rather than embedding these in the precompile, NVMpy provides the REPEAT operation to construct twiddle vectors from compact representations stored in Solidity `bytes constant` data.
For the largest layer (s=0, 512 twiddle pairs), twiddle data is loaded via `mcopy` (EIP-5656) at ~195 gas — far cheaper than the ~768 gas that 64 individual `mstore` calls would cost.
All 9 layers of twiddle data (4,128 bytes total) fit in a single `bytes constant`, with per-layer offsets computed from packed lookup constants at runtime.

## Backwards Compatibility

This EIP introduces a new precompile at a currently unused address.
No existing contracts are affected.
Contracts that call address `0x20` with an invalid input get a failed call (STATICCALL returns 0) that consumes the gas given to it. Before activation the same call succeeds with an empty output (empty account), so callers MUST check both the success flag and the output length.

## Test Cases

### ADD

Input (N=4, 8 lanes):

```
opFlag:             0x2B (ADD)
modulus/parameter:  100
inIndexBit:         2
lanes:              [1, 2, 3, 4, 10, 20, 30, 40]
```

Expected output (4 elements): `[11, 22, 33, 44]`.

### SUB with modular reduction

Input (N=4):

```
opFlag:             0x2D (SUB)
modulus/parameter:  12289
inIndexBit:         2
lanes:              [1, 2, 3, 4, 10, 20, 30, 40]
```

Expected output: `[12280, 12271, 12262, 12253]`.

### SUB on unreduced lanes

```
opFlag:             0x2D (SUB)
modulus/parameter:  12289
inIndexBit:         1
lanes:              [0, 4294967295, 4294967295, 0]     (N=2: A=[0, 4294967295], B=[4294967295, 0])
```

Expected output: `[1338, 10951]`.

### Invalid inputs (call fails)

- `N = 3` (input length 96 + 24), or `N = 2^17`;
- `inIndexBit = log2(N) + 1`, or `inIndexBit = 2^32` (no truncation);
- `opFlag` with a non-zero byte among bytes 0..30;
- MUL with `modulus/parameter = 2^32`;
- PERMUTE with `modulus/parameter != 0`.

### REPEAT

Input (N=8, K=2):

```
opFlag:             0x52 (REPEAT)
modulus/parameter:  2
inIndexBit:         3
lanes:              [42, 99, 0, 0, 0, 0, 0, 0,  0, 0, 0, 0, 0, 0, 0, 0]
```

Expected output: `[42, 42, 42, 42, 99, 99, 99, 99]`.

### STACK (block interleave)

Input (N=8, K=2, block=2):

```
opFlag:             0x54 (STACK)
modulus/parameter:  0x00020002 (K=2, block=2)
inIndexBit:         3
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

**CPU**: i7-1370P, gas table of each row (anchored to ecrecover at 3000 gas), Falcon NTT of the reference repository

| Implementation | Forward | Inverse | Roundtrip | vs Pure Yul |
|---|---|---|---|---|
| Pure Yul (reference) | 427,040 | 463,695 | 890,735 | 1.0× |
| NVMpy precompile, previous table | 19,786 | 20,541 | 40,327 | 22.1× |
| NVMpy precompile, v0.2.0 table | 39,823 | 39,846 | 79,669 | 11.2× |
| **NVMpy precompile, table of 2026-11-28 (libsecp256k1 anchor)** | **22,318** | **22,333** | **44,651** | **19.9×** |
| VECOP as an opcode (`0x4c`, not specified here, same table) | 12,000 | 11,907 | 23,907 | 37.3× |

The opcode row runs the same 43 operations per transform without STATICCALL and without the 96-byte headers; it gives the cost a companion opcode EIP would have.

### Complete verifiers

The ZKNOX Solidity verifiers (ETHFALCON 189c486, ETHDILITHIUM d46aa70) with the NTT chain moved to the precompile, and for ML-DSA UseHint and the w1 encoding (`pqverifiers/` in the reference repository). Same keys, signatures and API as the upstream verifiers, SHAKE left on the upstream EVM Keccak-f helper; py-evm with the table of 2026-11-28 (libsecp256k1 anchor only), NIST KAT 0.

| Scheme | Upstream | With VECOP | Change | VECOP calls |
|---|---|---|---|---|
| Falcon-512 | 646,615 | 542,062 | −16.2 % | 95 |
| Falcon-1024 | 1,185,671 | 942,377 | −20.5 % | 109 |
| ML-DSA-44 | 997,652 | 571,653 | −42.7 % | 149 |
| ML-DSA-65 | 1,208,141 | 626,568 | −48.1 % | 127 |
| ML-DSA-87 | 1,652,850 | 768,159 | −53.5 % | 139 |

What remains is mostly SHAKE: the Keccak-f helper accounts for 60 to 72 % of the gas of the VECOP verifiers. Keccak-f cannot use the precompile efficiently, since the operations are arithmetic: a bitsliced permutation (one state bit per lane, XOR as ADD and AND as MUL modulo 2^32) costs 232,453 gas against 44,007 for the EVM helper, and at least 76,560 gas from the table alone.

## Security Considerations

### Modular arithmetic correctness

Implementations MUST produce correct modular results for all valid inputs.
For moduli up to `2^32 - 1`, intermediate products `A[j] * B[j]` can reach `(2^32 - 1)^2 ≈ 1.8 × 10^19`, which fits in a 64-bit unsigned integer.
Implementations using Barrett or Montgomery reduction MUST be bit-exact with the reference on every valid input, including `m = 1`, moduli close to `2^32` and unreduced lanes: two clients that disagree on one output split the chain. The reference repository runs a differential test of the C/AVX2 kernel against the pure Go kernel (`precompile/tests/contracts_vecop_diff_test.go`).

### Denial of service

`N` is bounded by `2^NVMPY_MAX_LOG_N` and the gas of a call grows linearly with `N` above 1024. The caller also pays memory expansion for the `96 + 8N` input bytes.

### Out-of-bounds access

The PERMUTE operation accesses `B[A[j]]`.
Implementations MUST check that `A[j] < N` and return 0 for out-of-bounds indices.
No memory outside the input lanes may be accessed. The gather reads blocks of `2^inIndexBit` lanes alternately into A and B; it stays in bounds only because `N` is a power of two and `inIndexBit <= log2(N)`, which is why both are validity conditions and not caller conventions.

## Copyright

Copyright and related rights waived via [CC0](../LICENSE.md).
