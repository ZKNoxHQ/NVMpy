# NVMpy — Numeric Vector Modular Processing (y)utility

NVMpy is an EVM extension providing hardware-accelerated modular vector arithmetic for post-quantum cryptography on-chain. Two implementations:

- **Precompile** at address `0x20` — `staticcall`-based, pure Go kernel
- **Opcode** `0x4c` — inline EVM instruction, C/AVX2 kernel via CGO

Both implement the same 9-operation spec (ADD, SUB, MUL, DOT, PERMUTE, WHERE, REPEAT, RESHAPE, STACK). The Falcon-512 NTT runs at **7.6K gas forward / 7.4K inverse** (opcode, calibrated) or **19K / 20K** (precompile), down from **427K / 464K** in pure Yul — a **23× speedup** (precompile) or **59× speedup** (opcode).

## Quick Start

```bash
make help                    # show all targets
make test_precompile         # build geth + precompile, run NTT tests + gas
make test_opcode             # build geth + opcode, compile Yul NTT, bench
make test_compare            # build both, cross-check outputs, compare gas
make calibrate               # benchmark kernel, generate calibrated gas costs
make gasview                 # display current gas table
make shake                   # build geth + SHAKE-256 precompile (0x21), test
make bench                   # raw kernel benchmarks (Go/C/AVX2 vs ecrecover)
make clean                   # remove build artifacts
make GETH_DIR=~/my-geth ...  # override geth path (default: ~/go-ethereum)
```

## Precompile Specification

**Address**: `0x20` (precompile) / **Opcode**: `0x4c`

### Input ABI

128-byte header followed by packed big-endian uint32 lane data:

| Offset | Size | Field | Comment |
|---|---|---|---|
| 0 | 32 | `opFlag` | Operation selector |
| 32 | 32 | `modulus/parameter` | Per-operation (see below) |
| 64 | 32 | `inIndexBit` | Bit position for input gather |
| 96 | 32 | `outIndexBit` | Bit position for output permutation |
| 128 | 4×2N | `lanes` | `A[0..N-1]` then `B[0..N-1]`, big-endian uint32 |

**Output**: `4*N` bytes — N big-endian uint32 values (the result C).

### Operations (9 total)

| Op | Flag | Code | Semantics | numpy equivalent |
|---|---|---|---|---|
| ADD | `+` (0x2B) | 0 | `C[j] = (A[j] + B[j]) % mod` | `(A + B) % mod` |
| SUB | `-` (0x2D) | 1 | `C[j] = (A[j] + mod - B[j]) % mod` | `(A + mod - B) % mod` |
| MUL | `*` (0x2A) | 2 | `C[j] = (A[j] * B[j]) % mod` | `(A * B) % mod` |
| DOT | `.` (0x2E) | 3 | `C[0] = Σ A[j]*B[j] % mod` | `np.dot(A, B) % mod` |
| PERMUTE | `P` (0x50) | 4 | `C[j] = B[A[j]]`, OOB→0 | `B[A]` |
| WHERE | `W` (0x57) | 5 | `C[j] = mask_bit_j ? B[j] : A[j]` | `np.where(mask, B, A)` |
| REPEAT | `R` (0x52) | 6 | `C[j] = A[(j*K)/N]` | `np.repeat(A[:K], N//K)` |
| RESHAPE | `H` (0x48) | 7 | 2D transpose | `A.reshape(K, N//K).T.ravel()` |
| STACK | `T` (0x54) | 8 | block interleave | `np.stack([lo, hi], axis=1)` * |

\* In numpy, `lo` and `hi` carry their shape from a prior `reshape(groups, m)` and `stack(axis=1)` infers the block size implicitly. In the precompile, data is always flat — the block size is passed explicitly via `K | (block << 16)` in the `modulus/parameter` field.

### `modulus/parameter` interpretation

| Operation | Value | Comment |
|---|---|---|
| ADD, SUB, MUL, DOT | Modulus (0 = no reduction) | Standard modular arithmetic |
| PERMUTE | Must be 0 | Index-based lookup |
| WHERE | Raw 256-bit mask (big-endian) | Bit j selects A or B |
| REPEAT | K (repeat factor) | Stretch K elements to N positions |
| RESHAPE | K (row count) | 2D transpose |
| STACK | `K \| (block << 16)` | Block interleave |

### Gather

`inIndexBit` splits the `2*N` input lanes into A[N] and B[N]: lane `i` goes to A if `(i >> inBit) & 1 == 0`, B otherwise. This maps directly to NTT butterfly layers — `inIndexBit = s` is equivalent to `numpy.reshape(groups, m)` followed by column slicing.

### Gas

Gas is determined by a per-operation, per-size lookup table. Default: `50 + N`. After `make calibrate`, costs are anchored to ecrecover (3000 gas) and reflect actual C/AVX2 kernel performance.

## Falcon-512 NTT

### Per-layer flow (5 precompile calls)

```
REPEAT([compact_tw|pad], K)      → twiddles[512]
MUL([data|twiddles], mod=Q)      → products[512]
ADD(products, inBit=s, mod=Q)    → sums[256]
SUB(products, inBit=s, mod=Q)    → diffs[256]
STACK([sums|diffs], K=2, block=2^s) → data[512]
```

9 layers × 5 calls = 45 precompile calls (44 when s=0 uses mcopy instead of REPEAT).

### Correctness tests (precompile)

| Test | Property |
|---|---|
| Roundtrip | `iNTT(NTT(a)) == a` |
| Zero | `NTT(0) == 0` |
| Linearity | `NTT(a+b) == NTT(a) + NTT(b)` |
| Range | All outputs ∈ [0, 12289) |
| PolyMul Identity | `a × [1,0,...,0] == a` |

### Cross-check (precompile vs opcode)

Both implementations expose the same Solidity ABI. `make test_compare` deploys both, calls `nttForwardHash()` and `nttInverseHash()` on both, and verifies the keccak256 hashes match on the test polynomial `a[i] = (i×37+5) % 12289`.

## Gas Results

**CPU**: i7-1370P, calibrated gas table (AVX2, anchored to ecrecover at 3000 gas)

| Implementation | Forward | Inverse | Roundtrip | vs Pure Yul |
|---|---|---|---|---|
| Pure Yul (reference) | 427,040 | 463,695 | 890,735 | 1.0× |
| **Precompile (0x20)** | **19,786** | **20,541** | **40,327** | **22.1×** |
| **Opcode (0x4c)** | **7,640** | **7,353** | **14,993** | **59.4×** |

### Savings: precompile → opcode

| | Forward | Inverse | Roundtrip |
|---|---|---|---|
| Gas saved | 12,146 | 13,188 | 25,334 |
| Reduction | -61% | -64% | -63% |

The opcode advantage comes from eliminating per-call overhead: no `staticcall` frame (100 gas × ~45 calls), no 128-byte header construction, and no input data copy.

### NTT Optimization History

| Version | Forward | Inverse | Key change |
|---|---|---|---|
| Pure Yul | 427,040 | 463,695 | No precompile |
| Split-buffer | 221,878 | 229,270 | Separate even/odd buffers |
| WHERE merge | 147,453 | ~160,000 | WHERE op replaces mstore loops |
| Packed I/O + REPEAT | 71,100 | 82,587 | REPEAT op, packed uint32 |
| Zero-copy + inline | 54,671 | 62,607 | No buffer copies, inline zetas |
| Calibrated gas | 24,903 | 26,254 | AVX2-anchored gas costs |
| mcopy + unified constants | 19,275 | 20,691 | mcopy/datacopy, single TWIDDLES |
| STACK merge | 19,250 | 20,004 | STACK op replaces Yul bit-shuffling |
| **AVX2 STACK** | **19,786** | **20,541** | AVX2 unpack/memcpy for STACK |
| **Opcode + STACK** | **7,640** | **7,353** | 7-item stack, vecop_simple |

Full kernel benchmarks: **[BENCHMARKS.md](BENCHMARKS.md)**

## Repository Structure

```
NVMpy/
├── Makefile
├── README.md
├── BENCHMARKS.md                        ← raw benchmark data tables
├── calibrate.sh                         ← benchmark kernel → generate gas table
├── gen_default_gas.sh                   ← create default gas table if absent
│
├── EIPs/
│   ├── eip-nvmpy.md                    ← NVMpy precompile EIP draft
│   └── eip-shake256.md                 ← SHAKE-256 precompile EIP draft
│
├── precompile/                          ← Go/C kernel (shared by precompile + opcode)
│   ├── contracts_vecop.go                  9 ops, pure Go, 128B header, N output
│   ├── contracts_vecop_run.go              build-tag dispatch
│   ├── contracts_vecop_ckernel.go          CGO bridge to C/AVX2
│   ├── instructions_vecop.go               opcode handler
│   ├── precompile_fast.c                   AVX2 kernel (Barrett reduction)
│   ├── precompile_fast.h                   C header
│   ├── nvmpy_ntt_test.c                   standalone C NTT test (8 algebraic tests)
│   ├── contracts_vecop_ntt_test.go        Go NTT roundtrip (10 seeds)
│   ├── contracts_vecop_bench_test.go      Go kernel benchmarks
│   └── contracts_vecop_cbench_test.go     C/AVX2 kernel benchmarks
│
├── solidity/                            ← precompile NTT (Foundry)
│   └── src/
│       ├── FalconNTT_Fwd.sol               forward NTT, STACK merge, mcopy twiddles
│       ├── FalconNTT_Inv.sol               inverse NTT, STACK merge
│       ├── FalconNTT_Packed.sol            test harness + hash cross-check
│       └── FalconNTT_Yul.sol               reference: pure Yul (427K gas)
│
├── solidity2/                           ← opcode NTT (pure Yul, solc --strict-assembly)
│   └── src/
│       ├── FalconNTT_Fwd_Opcode.yul       forward NTT via verbatim 0x4c
│       └── FalconNTT_Inv_Opcode.yul       inverse NTT via verbatim 0x4c
│
├── SHAKE/                               ← SHAKE-256 precompile (0x21)
│
├── test_precompile.sh
├── test_opcode.sh
├── test_compare.sh
└── benchmark.sh
```

## Prerequisites

- Go 1.22+
- [Foundry](https://book.getfoundry.sh/getting-started/installation) (forge, cast) — for precompile path
- [solc](https://docs.soliditylang.org/en/latest/installing-solidity.html) 0.8.26+ — for opcode path (`--strict-assembly --evm-version cancun`)
- Geth source tree

## Authors

ZKNOX — Renaud Dubois, Simon Masson

## Status

Research prototype. Gas formula and ABI are provisional. Not audited.
