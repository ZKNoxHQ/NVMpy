# NVMpy — Numeric Vector Modular Processing (y)utility

NVMpy is an EVM extension providing hardware-accelerated modular vector arithmetic for post-quantum cryptography on-chain. Two implementations:

- **Precompile** at address `0x20` — `staticcall`-based, pure Go kernel
- **Opcode** `0x4c` — inline EVM instruction, C/AVX2 kernel via CGO

Both implement the same 7-operation spec. The Falcon-512 NTT runs at **29K gas forward / 31K inverse** (opcode) or **42K / 45K** (precompile), down from **427K / 464K** in pure Yul — a **15× speedup**.

## Quick Start

```bash
make help                    # show all targets
make test_precompile         # build geth + precompile, run NTT tests + gas
make test_opcode             # build geth + opcode, compile Yul NTT, bench
make test_compare            # build both, cross-check outputs, compare gas
make bench                   # kernel calibration (Go/C/AVX2 vs ecrecover)
make clean                   # remove build artifacts
make GETH_DIR=~/my-geth ...  # override geth path (default: ~/go-ethereum)
```

### Targets

| Target | What it does | Prerequisites |
|---|---|---|
| `test_precompile` | Integrates precompile into geth, builds, deploys Solidity NTT contracts, runs 6 correctness tests (roundtrip, zero, linearity, range, identity, convolution), prints gas table | Go, Foundry (forge, cast) |
| `test_opcode` | Integrates opcode into geth (CGO), compiles pure Yul NTT with `solc --strict-assembly`, deploys, benchmarks forward + inverse gas | Go, solc, cast |
| `test_compare` | Integrates both, single geth build, deploys all contracts, runs precompile correctness tests, cross-checks precompile vs opcode output hashes (forward + inverse), side-by-side gas table | Go, Foundry, solc, cast |
| `bench` | Runs Go benchmarks for all 7 ops × 9 sizes (N=4..1024) in 3 families: pure Go kernel, C/AVX2 kernel, full `Run()`. Calibrates against ecrecover (3000 gas). | Go |
| `clean` | Removes `solidity/out`, `bench_results.txt`, and VECOP files from geth `core/vm/` | — |

## Repository Structure

```
NVMpy/
├── Makefile
├── README.md
├── BENCHMARKS.md                        ← raw benchmark data tables
│
├── precompile/                          ← Go/C kernel (shared)
│   ├── contracts_vecop.go                  7 ops, pure Go
│   ├── contracts_vecop_run.go              build-tag dispatch
│   ├── contracts_vecop_ckernel.go          CGO bridge to C/AVX2
│   ├── instructions_vecop.go               opcode handler (WHERE + byte-swap)
│   ├── precompile_fast.c                   AVX2 kernel (Barrett reduction)
│   ├── precompile_fast.h                   C header
│   ├── contracts_vecop_test.go             36 Go unit tests
│   ├── contracts_vecop_bench_test.go       Go kernel benchmarks
│   └── contracts_vecop_cbench_test.go      C/AVX2 kernel benchmarks
│
├── opcode/                              ← opcode integration into geth
│   ├── integrate_vecop.sh                  patches opcodes.go, jump_table.go, params
│   └── precompile_fast.c/h                 C kernel (same source)
│
├── solidity/                            ← precompile NTT (Foundry, no via_ir)
│   ├── foundry.toml
│   └── src/
│       ├── FalconNTT_Fwd.sol               forward NTT (zero-copy, inline constants)
│       ├── FalconNTT_Inv.sol               inverse NTT
│       ├── FalconNTT_Packed.sol            test harness + hash cross-check
│       ├── FalconNTT_Yul.sol               reference: pure Yul (427K gas)
│       ├── VecOpBench.sol                  per-op EVM gas benchmarks
│       └── Chain8.sol, Chain8_Opcode.sol   chained staticcall benchmarks
│
├── solidity2/                           ← opcode NTT (pure Yul, solc --strict-assembly)
│   └── src/
│       ├── FalconNTT_Fwd_Opcode.yul       forward NTT via verbatim 0x4c
│       └── FalconNTT_Inv_Opcode.yul       inverse NTT via verbatim 0x4c
│
├── test_precompile.sh
├── test_opcode.sh
├── test_compare.sh
└── benchmark.sh
```

## Precompile Specification

**Address**: `0x20` (precompile) / **Opcode**: `0x4c`

### Input ABI (precompile)

160-byte header followed by packed big-endian uint32 lane data:

| Offset | Size | Field | Description |
|---|---|---|---|
| 0 | 32 | opFlag | Operation selector (see below) |
| 32 | 32 | modulus | Mod value. WHERE: raw 32-byte mask. REPEAT: K. |
| 64 | 32 | inIndexBit | Bit position for input gather |
| 96 | 32 | outIndexBit | Bit position for output scatter |
| 128 | 32 | outSide | Which side to write result (0 or 1) |
| 160 | 4×2N | lanes | `A[0..N-1]` then `B[0..N-1]`, big-endian uint32 |

### Stack ABI (opcode)

Pops 8, pushes 1 (status: 0=ok, 1=error):

```
inOffset | inLen | outOffset | inBit | outBit | outSide | op | modulus
```

Operates directly on caller memory. No headers, no data copy.

### Operations (7 total)

| Op | Flag | Code | Semantics |
|---|---|---|---|
| ADD | `+` (0x2B) | 0 | `C[j] = (A[j] + B[j]) % mod` |
| SUB | `-` (0x2D) | 1 | `C[j] = (A[j] + mod - B[j]) % mod` |
| MUL | `*` (0x2A) | 2 | `C[j] = (A[j] * B[j]) % mod` |
| DOT | `"dot-product"` | 3 | `C[0] = Σ A[j]*B[j] % mod` |
| PERMUTE | `P` (0x50) | 4 | `C[j] = B[A[j]]`, OOB→0 |
| WHERE | `W` (0x57) | 5 | `C[j] = mask_bit_j ? B[j] : A[j]` |
| REPEAT | `R` (0x52) | 6 | `C[j] = A[(j*K)/N]` |

### Gather/Scatter

`inIndexBit` selects which bit of the lane index determines A vs B side: `(i >> b) & 1 == 0` → A, else → B. This maps directly to NTT layers without external permutations.

### Gas

| Path | Formula | MUL(N=512) |
|---|---|---|
| Precompile | `50 + N` | 562 |
| Opcode | `8 + N` | 520 |

### Usage

**Precompile** (Solidity inline assembly) — builds a 160-byte header in memory then `staticcall`:

```solidity
assembly ("memory-safe") {
    // Header: op, modulus, inBit, outBit, outSide
    mstore(B, 0x2a)           // MUL
    mstore(add(B, 32), 12289) // modulus
    mstore(add(B, 64), 9)     // inBit
    mstore(add(B, 96), 9)     // outBit
    mstore(add(B, 128), 0)    // outSide
    // data is already at B+160
    if iszero(staticcall(gas(), 0x20, B, 4256, add(B, 160), 2048)) {
        revert(0,0)
    }
}
```

5 mstores + 1 staticcall per call. Data sits after the header (offset 160). Compiled with standard `forge build` (no `via_ir`).

**Opcode** (pure Yul, `solc --strict-assembly`) — 8 values on the stack, one instruction:

```yul
pop(verbatim_8i_1o(hex"4c",
    B,              // inOffset
    4096,           // inLen
    add(B, 4096),   // outOffset
    9,              // inBit
    9,              // outBit
    0,              // outSide
    2,              // op (MUL=2)
    12289           // modulus
))
```

No header, no mstore, no call frame. The opcode reads/writes EVM memory directly. Requires `solc --strict-assembly` (standalone Yul compiler) — `verbatim` is not available in Solidity inline assembly.

## Falcon-512 NTT

### Per-layer flow (5 VECOP calls per layer)

```
REPEAT(zetas, K)         → zext       // build twiddle factors
MUL(data × zext)         → prod       // pointwise multiply
ADD(prod, inBit=s)       → o1         // upper half, outSide=0
SUB(prod, inBit=s)       → o2         // lower half, outSide=1
WHERE(o1|o2, mask_s)     → data       // merge back
```

9 layers × 5 calls + special cases = 45 precompile calls or ~40 opcode calls.

### Correctness tests (precompile)

| Test | Property |
|---|---|
| Roundtrip | `iNTT(NTT(a)) == a` |
| Zero | `NTT(0) == 0` |
| Linearity | `NTT(a+b) == NTT(a) + NTT(b)` |
| Range | All outputs ∈ [0, 12289) |
| PolyMul Identity | `a × [1,0,...,0] == a` |
| Convolution | `(1+2x+3x²)(4+5x) == 4+13x+22x²+15x³` |

### Cross-check (precompile vs opcode)

Both implementations compute `keccak256` of the packed NTT output on the same test polynomial `a[i] = (i×37+5) % 12289`. Forward and inverse hashes must match.

## Gas Results

**CPU**: i7-1370P

| Implementation | Forward | Inverse | Roundtrip | vs Pure Yul |
|---|---|---|---|---|
| Pure Yul | 427,040 | 463,695 | 890,735 | 1.0× |
| **Precompile (0x20)** | **42,032** | **44,790** | **86,822** | **10.3×** |
| **Opcode (0x4c)** | **28,789** | **30,697** | **59,486** | **15.0×** |

### Savings: precompile → opcode

| | Forward | Inverse | Roundtrip |
|---|---|---|---|
| Gas saved | 13,243 | 14,093 | 27,336 |
| Reduction | -31% | -31% | -31% |

Source: eliminated warm STATICCALL (100 gas × 45 calls), header mstore (160 bytes × 3 zones), call frame overhead. The opcode operates directly on EVM memory via `verbatim_8i_1o(0x4c, ...)` in pure Yul compiled with `solc --strict-assembly`.

### NTT Optimization History

| Version | Forward | Inverse | Key change |
|---|---|---|---|
| Pure Yul | 427,040 | 463,695 | No precompile |
| Split-buffer | 221,878 | 229,270 | Separate even/odd buffers |
| WHERE merge | 147,453 | ~160,000 | WHERE op replaces mstore loops |
| Packed I/O + REPEAT | 71,100 | 82,587 | REPEAT op, packed uint32 |
| Zero-copy + inline | 54,671 | 62,607 | No buffer copies, inline zetas |
| Precompile final | 42,032 | 44,790 | REPEAT all layers, WHERE identity |
| **Opcode final** | **28,789** | **30,697** | Inline opcode, WHERE identity scaling |

Full kernel benchmarks: **[BENCHMARKS.md](BENCHMARKS.md)**

## Gas Analysis

### Forward NTT cost breakdown — Precompile (42,032 gas)

| Component | Gas | % |
|---|---|---|
| RequiredGas (50+N) × 45 calls | 20,170 | 48% |
| Warm STATICCALL (100) × 45 | 4,500 | 11% |
| Header mstore + memory | 2,700 | 6% |
| EVM overhead (inline constants, masks, loops) | 14,662 | 35% |

### Forward NTT cost breakdown — Opcode (28,789 gas)

| Component | Gas | % |
|---|---|---|
| gasVecop (8+N) × ~40 calls | ~13,000 | 45% |
| EVM mstore (inline zetas, masks) | ~14,000 | 49% |
| Merge copy s=8 (64 mstores) | ~1,800 | 6% |

### Remaining optimizations

| Optimization | Precompile | Opcode | Requires |
|---|---|---|---|
| Recalibrate gas to AVX2 cost | -16,300 | -12,800 | Gas formula change |
| Dispatch precompile Run() → AVX2 | required | already done | Build tag `vecop_avx2` |
| ADDSUB fused op | -4,700 | -4,700 | New op in spec |
| WHERE 512-bit tiling | -1,500 | -1,500 | Kernel change |
| **Estimated floor** | **~24,000** | **~5,000** | |

The precompile floor is ~22K (warm calls + EVM overhead). The opcode floor is ~5K (EVM mstore for zeta constants only).

## Prerequisites

- Go 1.22+
- [Foundry](https://book.getfoundry.sh/getting-started/installation) (forge, cast) — for precompile path
- [solc](https://docs.soliditylang.org/en/latest/installing-solidity.html) 0.8.26+ — for opcode path (`--strict-assembly`)
- Geth source tree

## Authors

ZKNOX — Renaud Dubois, Simon Masson

## Status

Research prototype. Gas formula and ABI are provisional. Not audited.
