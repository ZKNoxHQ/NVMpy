# VECOP — Vector Operations Precompile for Ethereum

VECOP is an Ethereum precompile (address `0x20`) providing hardware-accelerated modular vector arithmetic. It targets post-quantum cryptography workloads on-chain — NTT-based polynomial multiplication for lattice signatures (Falcon, Dilithium/ML-DSA).

## Architecture

```
vecop/
├── gethfork/               ← Geth fork: precompile implementation + calibration
│   ├── contracts_vecop.go          PureGo kernel (all platforms)
│   ├── contracts_vecop_run.go      Build tag dispatch (purego default)
│   ├── contracts_vecop_cgo.go      CGO bridge (build tag: vecop_avx2)
│   ├── contracts_vecop_test.go     Go unit tests (7 tests)
│   ├── precompile_fast.c           AVX2 kernel (Barrett reduction)
│   ├── precompile_vecop.h          C header
│   ├── run_all.sh                  One-click: patch geth + build + test
│   ├── create_vecop_fork.sh        Minimal: just patch geth source
│   └── calibration/
│       ├── calibration_bench_test.go   Go benchmarks (ADD/SUB/MUL/DOT × N)
│       ├── calibrate_gas.py            Linear regression → gas formula
│       └── setup_and_calibrate.sh      Run benchmarks + compute gas
│
└── solidity/               ← Solidity: on-chain tests + Falcon NTT
    ├── foundry.toml
    ├── run_forge_tests.sh          One-click: build geth + deploy + test + gas
    ├── src/
    │   ├── VecOpTest.sol           VECOP precompile test harness (6 tests)
    │   └── FalconNTT.sol           Falcon-512 NTT via VECOP (27 calls/NTT)
    └── README.md
```

## Precompile Specification

**Address**: `0x20`

**Input ABI** (160-byte header + lane data):

| Offset | Size | Field | Description |
|--------|------|-------|-------------|
| 0 | 32 | op | `'+'` (0x2B), `'-'` (0x2D), `'*'` (0x2A), `"dot-product"` |
| 32 | 32 | modulus | Modular arithmetic mod this value (0 = no mod) |
| 64 | 32 | inIndexBit | Bit index for input gather (NTT butterfly layer) |
| 96 | 32 | outIndexBit | Bit index for output scatter |
| 128 | 32 | outSide | Which side to write (0 or 1) |
| 160 | 4×2N | lanes | Big-endian uint32 values: A[0..N-1], B[0..N-1] |

**Operations**: elementwise on N-element vectors A, B:
- **ADD**: `C[i] = (A[i] + B[i]) % mod`
- **SUB**: `C[i] = (A[i] + mod - B[i]) % mod` (branchless)
- **MUL**: `C[i] = (A[i] * B[i]) % mod`
- **DOT**: scalar `Σ A[i] * B[i] % mod`

**Gather/scatter**: `inIndexBit` selects which bit of the index determines A vs B side. This maps directly to NTT butterfly layers without external permutations.

**Gas**: `RequiredGas = 8 + N` (PureGo conservative)

## Implementations

### PureGo (default)
Native `%` operator for all modular ops. No Barrett, no CGO overhead. Runs on all platforms.

**Performance**: ~17 ns/element (MUL mod worst case, i7-1370P)

### AVX2 (opt-in: `-tags vecop_avx2`)
C kernel with Barrett reduction via `_mm256_mul_epu32`. 8 elements per cycle, no vectorized DIV.

**Performance**: ~1.3 ns/element (MUL mod, same CPU) — **13× faster**

CGO overhead (~300 ns) makes PureGo faster for N < 16.

## Quick Start

### 1. Fork geth

```bash
cd gethfork/
./run_all.sh ~/go-ethereum    # patches geth, builds, runs Go tests
```

### 2. Run Solidity tests

```bash
cd solidity/
./run_forge_tests.sh ~/go-ethereum
```

This builds geth, starts a `--dev` node, deploys contracts via `cast send`, and runs all tests via `cast call` (executed by geth's EVM with the real precompile).

### 3. Calibrate gas

```bash
cd gethfork/calibration/
./setup_and_calibrate.sh ~/go-ethereum
```

Runs Go benchmarks at N=4..1024, fits linear regression anchored to ecrecover (3000 gas / ~54μs), outputs `baseGas` and `perElemGas`.

## Gas Analysis

### Precompile cost (RequiredGas)

Formula: `8 + N`

| N | Gas | vs ecrecover (3000 gas) |
|---|---|---|
| 256 | 264 | 0.09× |
| 512 | 520 | 0.17× |
| 1024 | 1032 | 0.34× |

### EVM overhead per STATICCALL

Measured via `gasleft()` before/after:

| Component | Gas |
|---|---|
| STATICCALL warm (EIP-2929) | 100 |
| RequiredGas (8+N) | 8+N |
| Internal overhead | ~19 |
| **Total per call** | **127 + N** |

The precompile itself is cheap. The EVM call/data overhead dominates for large N — an inherent limitation of the precompile model vs a native opcode.

## Falcon-512 NTT

`FalconNTT.sol` implements a full Falcon-512 NTT (N=512, q=12289) using VECOP:

- **Forward NTT**: 9 layers × 3 VECOP (MUL + ADD + SUB) = 27 calls
- **Inverse NTT**: 9 layers × 3 VECOP + 2 scaling MULs = 29 calls
- **Polynomial multiply**: 2×forward + pointwise + inverse = 85 VECOP calls
- **Twiddles**: hardcoded as 2048-byte hex constant in bytecode (zero SLOAD)

### Measured gas (geth --dev)

| Operation | Gas | VECOP calls |
|---|---|---|
| NTT forward | ~5.0M | 27 |
| NTT inverse | ~5.1M | 29 |
| Full poly_mul | ~15M | 85 |

Breakdown: ~2% precompile, ~98% EVM (memory allocation, Solidity loops for merge/prepare, pack/unpack serialization).

### Correctness tests

| Test | Property |
|---|---|
| Roundtrip | iNTT(NTT(a)) == a |
| Linearity | NTT(a+b) == NTT(a) + NTT(b) |
| Range | all outputs ∈ [0, q) |
| Zero | NTT(0) == 0 |
| Identity | a × [1,0,...,0] == a |
| Convolution | (1+2x+3x²)(4+5x) == 4+13x+22x²+15x³ |

## Optimization Notes

### What was done
- Buffer reuse: 3 fixed `uint32[512]` + 2 `bytes` buffers per NTT, zero allocation in the 9-layer loop
- Assembly pack/unpack: 8 uint32 per MLOAD/MSTORE word (unrolled)
- Hardcoded twiddles: `bytes constant` in bytecode, decoded via assembly (~5K gas vs 1M SLOAD)
- Branchless SUB: `a + mod - b` then single `%` (PureGo), single Barrett (AVX2)

### What would help further
- **MULADD/MULSUB op**: fused multiply-accumulate would cut VECOP calls from 27 to ~18 per NTT
- **Native opcode** instead of precompile: eliminates STATICCALL overhead (100 gas) and serialization, could reduce NTT from 5M to ~50K gas
- **Assembly merge/prepare**: current Solidity loops (~25 gas × 512 iterations) could be replaced with word-level assembly

## Prerequisites

- Go 1.22+
- [Foundry](https://book.getfoundry.sh/getting-started/installation) (forge, cast)
- Patched geth (via `gethfork/run_all.sh`)

## Authors

ZKNOX — Renaud Dubois, Simon Masson, Yoon Hyoung Lee

## Status

Research prototype — gas formula and ABI are provisional (`TODO: calibrate` in source). Not audited.
