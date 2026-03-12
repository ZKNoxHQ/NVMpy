# NVMpy — VECOP Precompile for Post-Quantum Ethereum

VECOP is an Ethereum precompile (address `0x20`) providing hardware-accelerated modular vector arithmetic. It targets post-quantum cryptography on-chain — Falcon-512 NTT polynomial multiplication at 42K gas (9.3× faster than pure Yul).

**EIP-7885** — vectorized arithmetic for lattice-based signatures.

## Repository Structure

```
NVMpy/
├── precompile/
│   ├── contracts_vecop.go              Pure Go kernel (7 ops, all platforms)
│   ├── contracts_vecop_run.go          Build-tag dispatch (pure Go default)
│   ├── contracts_vecop_ckernel.go      CGO bridge to C/AVX2 kernel
│   ├── contracts_vecop_test.go         Go unit tests (36 tests)
│   ├── contracts_vecop_bench_test.go   Go kernel benchmarks (all ops × all sizes)
│   ├── contracts_vecop_cbench_test.go  C/AVX2 kernel benchmarks
│   ├── precompile_fast.c              AVX2 kernel (Barrett reduction)
│   └── precompile_fast.h              C header
│
├── solidity/
│   ├── foundry.toml                   via_ir=true, solc 0.8.26, cancun
│   └── src/
│       ├── FalconNTT_Fwd.sol          Forward NTT (zero-copy, inline constants)
│       ├── FalconNTT_Inv.sol          Inverse NTT (zero-copy, inline constants)
│       ├── FalconNTT_Packed.sol       Test harness (roundtrip, linearity, convolution)
│       ├── FalconNTT_Yul.sol          Reference: pure Yul NTT (393K gas)
│       ├── VecOpBench.sol             Per-op EVM gas benchmarks
│       ├── Chain8.sol                 8-chained VECOP staticcalls
│       └── Chain8_Opcode.sol          Same, opcode path
│
├── rebuild_and_test.sh                Full pipeline: integrate + build + test + bench
├── run_packed.sh                      Compile + deploy + NTT tests + gas table
├── benchmark.sh                       Go/C/AVX2 kernel calibration (all ops × N)
├── test_precompile.sh                 Go unit test runner
├── BENCHMARKS.md                      Raw benchmark data tables
└── README.md                          This file
```

## Precompile Specification

**Address**: `0x20`

### Input ABI

160-byte header followed by packed big-endian uint32 lane data:

| Offset | Size | Field | Description |
|---|---|---|---|
| 0 | 32 | opFlag | Operation selector (see below) |
| 32 | 32 | modulus | Modular arithmetic mod this value. WHERE: raw 32-byte mask. REPEAT: K value. |
| 64 | 32 | inIndexBit | Bit position for input gather |
| 96 | 32 | outIndexBit | Bit position for output scatter |
| 128 | 32 | outSide | Which side to write result (0 or 1) |
| 160 | 4×2N | lanes | `A[0..N-1]` then `B[0..N-1]`, big-endian uint32 |

### Operations (7 total)

| Op | Flag (byte 31) | Semantics | modulus field |
|---|---|---|---|
| **ADD** | `+` (0x2B) | `C[j] = (A[j] + B[j]) % mod` | modulus |
| **SUB** | `-` (0x2D) | `C[j] = (A[j] + mod - B[j]) % mod` | modulus |
| **MUL** | `*` (0x2A) | `C[j] = (A[j] * B[j]) % mod` | modulus |
| **DOT** | `"dot-product"` | `C[0] = Σ A[j]*B[j] % mod` | modulus |
| **PERMUTE** | `P` (0x50) | `C[j] = B[A[j]]`, OOB→0 | must be 0 |
| **WHERE** | `W` (0x57) | `C[j] = mask_bit_j ? B[j] : A[j]` | raw 32-byte mask, tiled at 256 bits |
| **REPEAT** | `R` (0x52) | `C[j] = A[(j*K)/N]` | K (repeat factor) |

### Gather/Scatter

The `inIndexBit` and `outIndexBit` parameters control how 2N input lanes are split into vectors A and B. Bit `b` of lane index `i` determines the side: `(i >> b) & 1 == 0` → A, else → B. This maps directly to NTT layers without external permutations.

### Gas Formula

Current: `RequiredGas = 50 + N`

See [Gas Analysis](#gas-analysis) for calibrated alternatives.

## Quick Start

### 1. Full rebuild + test + benchmark

```bash
./rebuild_and_test.sh [GETH_DIR]
```

Integrates the precompile into geth, builds, runs Go unit tests, deploys Solidity contracts, runs NTT correctness tests, and produces a gas benchmark table for all operations.

### 2. NTT tests only (assumes geth already built)

```bash
./run_packed.sh [GETH_BIN]
```

Compiles Solidity, starts a geth dev node, deploys FalconNTT_Packed + FalconNTT_Yul, runs 6 correctness tests, cross-checks forward/inverse against Yul reference, and prints gas benchmarks.

### 3. Kernel calibration benchmarks

```bash
./benchmark.sh [GETH_DIR]
```

Runs Go benchmarks for 7 ops × 9 sizes (N=4..1024) in 3 families:

| Family | What it measures | Overhead included |
|---|---|---|
| `BenchmarkGoKernel*` | Pure Go kernel | None |
| `BenchmarkCKernel*` | C/AVX2 kernel via CGO | CGO call (~370 ns) |
| `BenchmarkRun*` | Full `pc.Run()` | Parsing + BE encode/decode + kernel |

Calibrates against ecrecover (3000 gas) and outputs per-operation gas formulas.

Full results: **[BENCHMARKS.md](BENCHMARKS.md)**

## Falcon-512 NTT Implementation

### Architecture

Each NTT layer is 5 precompile calls (zero-copy memory layout, 12,768 bytes):

```
REPEAT (or copy)  →  build zeta_ext
MUL               →  data × zeta_ext
ADD               →  upper half (outSide=0)
SUB               →  lower half (outSide=1)
WHERE             →  merge halves back to data
```

9 layers × 5 calls + special cases = **45 staticcalls** per forward NTT.

### Memory Layout (forward, B = base pointer)

```
B+0:      mul_h    (160)  — static MUL header
B+160:    data     (2048) — polynomial coefficients
B+2208:   zext     (2048) — zeta extension (REPEAT output)
B+4256:   ar_h     (160)  — ADD/SUB header (rebuilt per layer)
B+4416:   prod     (2048) — MUL output first half
B+6464:   (waste)  (2048) — MUL output second half
B+8512:   wh_h     (160)  — WHERE/REPEAT header (shared)
B+8672:   o1       (2048) — ADD output / REPEAT input
B+10720:  o2       (2048) — SUB output
```

### Key Optimizations

- **Zero-copy**: MUL reads `[data|zext]` directly, no buffer copies
- **Inline REPEAT constants**: layers s≥1 use inline `mstore` for zeta pairs, eliminating the 6KB `MIXED_ZETAS` constant down to 2KB for s=0 only
- **2×WHERE merge for s=8**: mask tiling at 256 bits requires two N=256 WHERE calls instead of one N=512
- **WHERE identity copy**: inverse NTT `data→mrgd` copy replaced by `WHERE(mask=0)` = 662 gas vs 2100 gas loop
- **Commutative MUL**: `[data|zext]` layout works since `data×zeta = zeta×data`

### Correctness Tests

| Test | Property |
|---|---|
| Roundtrip | `iNTT(NTT(a)) == a` for all coefficients |
| Zero | `NTT([0,...,0]) == [0,...,0]` |
| Linearity | `NTT(a+b) == NTT(a) + NTT(b)` (mod q) |
| Range | All outputs ∈ [0, 12289) |
| PolyMul Identity | `a × [1,0,...,0] == a` |
| Convolution | `(1+2x+3x²)(4+5x) == 4+13x+22x²+15x³` |

## Benchmarks Summary

**CPU**: i7-1370P | **Reference**: ecrecover = 46,741 ns = 3000 gas

### C/AVX2 Kernel at N=512 (pure computation cost)

| Op | ns | Calibrated gas | Speedup vs Go |
|---|---|---|---|
| ADD | 1,070 | 69 | 8.5× |
| SUB | 1,109 | 71 | 8.2× |
| MUL | 1,082 | 69 | 8.2× |
| DOT | 383 | 25 | 30.0× |
| PERMUTE | 608 | 39 | 11.3× |
| WHERE | 881 | 57 | 8.5× |
| REPEAT | 3,124 | 201 | 3.1× |

### NTT Gas (measured via geth --dev)

| Implementation | Forward | Inverse | Ratio vs Pure Yul |
|---|---|---|---|
| Pure Yul (no precompile) | 393,715 | 473,422 | 1.0× |
| Split-buffer v5 | 221,878 | 229,270 | 1.8× |
| WHERE merge | 147,453 | ~160,000 | 2.7× |
| Packed I/O + REPEAT | 71,100 | 82,587 | 5.5× |
| Zero-copy + inline constants | 54,671 | 62,607 | 7.2× |
| **REPEAT s≥1 + WHERE identity** | **42,314** | **45,108** | **9.3×** |

Full data: **[BENCHMARKS.md](BENCHMARKS.md)**

## Gas Analysis

### Current formula: `gas = 50 + N`

Applied uniformly to all 7 ops. Total NTT forward RequiredGas = 20,170.

### NTT Forward Cost Breakdown (42,314 gas)

| Component | Gas | % | Description |
|---|---|---|---|
| RequiredGas (50+N per call) | 20,170 | 48% | 45 precompile calls |
| Warm address (100 per call) | 4,500 | 11% | EIP-2929 warm STATICCALL |
| EVM overhead | 17,644 | 42% | mstore headers, mask setup, inline constants, loops |
| **Total** | **42,314** | **100%** | |

### Hypothesis 1: Calibrated gas from AVX2 benchmarks

Using ecrecover as anchor (3000 gas = 46,741 ns → 1 gas = 15.58 ns):

| Call type | Count | Current gas/call | Calibrated gas/call | Δ |
|---|---|---|---|---|
| REPEAT(N=512) | 8 | 562 | 200 | -362 |
| MUL(N=512) | 9 | 562 | 69 | -493 |
| ADD(N=256) | 9 | 306 | 47 | -259 |
| SUB(N=256) | 9 | 306 | 48 | -258 |
| WHERE(N=512) | 8 | 562 | 57 | -505 |
| WHERE(N=256) | 2 | 306 | 33 | -273 |
| **Total RequiredGas** | **45** | **20,170** | **3,598** | **-16,572** |

**NTT forward with calibrated gas: 42,314 → 25,742 (-39%)**

### Hypothesis 2: Native opcode (no STATICCALL overhead)

Eliminates warm call (100 gas), header mstore (~60 gas), call frame (~50 gas) per call:

| Component | Precompile | Opcode | Savings |
|---|---|---|---|
| RequiredGas | 3,598 | 3,598 | 0 |
| Warm address (100×45) | 4,500 | 0 | -4,500 |
| Header mstore (5×45) | 2,700 | 0 | -2,700 |
| Call frame (45) | 2,000 | 0 | -2,000 |
| Memory for headers | 1,500 | 0 | -1,500 |
| EVM overhead (remaining) | 11,444 | 11,444 | 0 |
| **Total** | **25,742** | **15,042** | **-10,700** |

**NTT forward with opcode: ~15K gas**

### Summary

| Scenario | Forward gas | Speedup vs Yul | Speedup vs current |
|---|---|---|---|
| Current (50+N) | 42,314 | 9.3× | 1.0× |
| AVX2-calibrated gas | 25,742 | 15.3× | 1.6× |
| + Native opcode | ~15,000 | 26× | 2.8× |

### Incompressible floor

With the precompile model, the floor is **~22K gas** (EVM overhead + warm calls), even if RequiredGas = 0. The opcode path is required to break below 22K.

## Prerequisites

- Go 1.22+
- [Foundry](https://book.getfoundry.sh/getting-started/installation) (forge, cast)
- Geth source tree (patched via `rebuild_and_test.sh`)

## Authors

ZKNOX — Renaud Dubois, Simon Masson, Yoon Hyoung Lee

## Status

Research prototype for EIP-7885. Gas formula and ABI are provisional. Not audited.
