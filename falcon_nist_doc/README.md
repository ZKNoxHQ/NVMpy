# NVMpy — Numeric Vector Modular Processing (y)utility

NVMpy is an EVM extension providing hardware-accelerated modular vector arithmetic for post-quantum cryptography on-chain. Two implementations:

- **Precompile** at address `0x20` — `staticcall`-based, pure Go / C+AVX2 kernel
- **Opcode** `0x4c` — inline EVM instruction, C/AVX2 kernel via CGO

Both implement the same 9-operation spec (ADD, SUB, MUL, DOT, PERMUTE, WHERE, REPEAT, RESHAPE, STACK). The Falcon-512 NTT kernel runs at **16.5K gas forward / 16.5K inverse** (precompile, isolated kernel) down from **427K / 464K** in pure Yul.

At the signature level, NVMpy accelerates a full ETHFALCON verification from **1.48M gas (pure Yul)** down to **371K gas (NVMpy precompile)** — a **3.99× end-to-end speedup**.

A **NIST FIPS 205 compliant** variant `ZKNOX_falcon_NVMpy` is also provided (using SHAKE-256 via the precompile at `0x21`). It validates against all 100 official NIST round-3 KAT vectors at **374K gas per verification** — only +0.77% over ETHFALCON, despite being fully NIST-compliant.

## Quick Start

```bash
make help                    # show all targets
make test_ethfalcon          # full ethfalcon verify bench vs pure-Yul baseline
make test_falcon             # NIST falcon (SHAKE-256) verify bench, 1 vector
make test_falcon_nist        # NIST falcon validation on 100 KAT vectors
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

## ETHFALCON Verification Benchmark

The full signature-verification pipeline (hash-to-point + HALFMUL + normalize) has been ported from the reference [ZKNOX `ZKNOX_ethfalcon.sol`](https://github.com/ZKNoxHQ/falcon) to use the NVMpy precompile. The Solidity contract `ZKNOX_ethfalcon_NVMpy` is a **drop-in replacement** with an identical `verify(bytes, bytes, uint256[], uint256[])` ABI.

### Reproducing

```bash
# Requires: geth source tree at ~/go-ethereum, forge, cast, jq, python3
./test_ethfalcon_nvmpy.sh ~/go-ethereum
```

This script (12 passing tests):
1. Patches geth with the VECOP precompile (address 0x20)
2. Builds geth with `CGO_ENABLED=1`, launches a local dev node
3. Deploys `ZKNOX_ethfalcon_NVMpy` + baseline `ZKNOX_ethfalcon` (pure-Yul reference)
4. Runs compatibility tests against 5 KAT vectors
5. Benchmarks all public APIs (kernel and end-to-end), computing the speedup ratio

### Results

Measured on an **Intel i7-1370P** (AVX2), averaged over 5 test vectors. Execution gas excludes the calldata intrinsic.

#### End-to-end verification

| Verifier | Execution gas | vs baseline |
|---|---|---|
| Baseline `ZKNOX_ethfalcon` (pure-Yul) | **1,480,158** | 1.00× |
| `ZKNOX_ethfalcon_NVMpy.verify` | **370,790** | **3.99×** |
| `ZKNOX_ethfalcon_NVMpy.verifyPacked` | 319,986 | 4.63× |
| `ZKNOX_ethfalcon_NVMpy.verifyCore` (no hashToPoint) | 287,509 | 5.15× |
| `ZKNOX_ethfalcon_NVMpy.verifyCorePacked` (fully packed) | **227,639** | **6.50×** |

Compared to the baseline, `verify` saves **1,109,368 gas per signature (74.9%)**.

#### Polynomial multiplication primitive

| Primitive | Gas | Notes |
|---|---|---|
| `halfMul` (compact I/O) | 119,030 | falcon-compatible format |
| `halfMulPacked` (uint32 BE I/O) | **59,469** | NVMpy-native format |

`halfMulPacked` computes `Compact(NTTINV(NTT(Expand(s2)) × Expand(ntth)))` via two NTT calls plus one vectorized modular multiply — a complete negacyclic polynomial product on F_12289[X]/(X^512+1) in under 60K gas.

#### Isolated kernel costs (gasleft() deltas, no I/O marshalling)

| Kernel | Gas |
|---|---|
| `_nttFwdPacked` (45 staticcalls to 0x20) | 16,513 |
| `_nttInvPacked` (43 staticcalls to 0x20) | 16,523 |
| `_vecMulModPacked` (1 staticcall) | 825 |
| `halfMul` kernel (compact format, includes 2× unpack) | 71,587 |
| `halfMul` kernel PACKED (no unpack) | 33,799 |
| `_hashToPointEVMInline` (Keccak-CTR XOF, expanded 16KB output) | 94,161 |
| `_hashToPointEVMCompact` (1KB output) | 112,404 |

### Architecture

The full `ZKNOX_ethfalcon_NVMpy` verifier lives in a single contract (15,940 bytes of bytecode) with all NTT logic inlined via the `ZKNOX_NTT_NVMpy_Fast` abstract contract. Coefficients stay in a 32 KB scratch buffer as packed uint32 big-endian throughout the HALFMUL pipeline — no cross-contract calls, no `uint256[](512)` marshalling between stages.

Two coefficient formats are supported:
- **Compact** (`uint256[32]`, 1 KB): falcon's native 16×uint16 LE per word layout, for backward ABI compatibility.
- **Packed uint32 BE** (`bytes(2048)`, 2 KB): NVMpy-native layout matching the VECOP precompile's input contract. Skipping the `_unpackCompactToU32` step saves ~15K gas per unpack avoided.

Both formats are exposed through paired APIs (`verify`/`verifyPacked`, `halfMul`/`halfMulPacked`, etc.), letting integrators choose between ABI compatibility and peak gas efficiency.

See **[ETHFALCON_BENCH.md](ETHFALCON_BENCH.md)** for the full measurement table and methodology.

## Falcon-512 NIST Verification Benchmark

`ZKNOX_falcon_NVMpy` is the **NIST FIPS 205 compliant** variant: it uses SHAKE-256 (FIPS 202) for the hash-to-point step, exactly as required by the NIST specification. The hash-to-point XOF is delegated to the NVMpy SHAKE-256 precompile at address `0x21`, while the NTT continues to use the VECOP precompile at `0x20`.

The contract is a drop-in replacement for the pure-Yul `ZKNOX_falcon` from the [falcon repo](https://github.com/ZKNoxHQ/falcon) with identical external ABI: `verify(bytes message, bytes salt, uint256[] s2, uint256[] ntth)`.

### NIST KAT compliance

**Validated against the official NIST round-3 KAT submission**:

```bash
./test_falcon_nist_kat.sh ~/go-ethereum 100
# 🎯 NIST FIPS 205 compliance: ALL 100/100 vectors validated
```

Every signature in `falcon512-KAT.rsp` (100 vectors covering message lengths from 33 to ~1700 bytes) verifies correctly through `ZKNOX_falcon_NVMpy`, with bit-exact equivalence to the reference pure-Yul `ZKNOX_falcon`.

### Reproducing

```bash
# Quick: single vector validation + gas bench
./test_falcon_nvmpy.sh ~/go-ethereum

# Full: 100 NIST KAT vectors (~5–7 min)
./test_falcon_nist_kat.sh ~/go-ethereum 100
```

Both scripts require both precompiles installed in geth — easiest is to first run `test_ethfalcon_nvmpy.sh` (installs VECOP 0x20), then `test_falcon_nvmpy.sh` (adds SHAKE-256 0x21), then `test_falcon_nist_kat.sh` for full validation.

### Results

#### End-to-end verification

| Verifier | Execution gas | Notes |
|---|---|---|
| `ZKNOX_falcon_NVMpy.verify` | **373,632** | NIST FIPS 205 |
| ETHFALCON `ZKNOX_ethfalcon_NVMpy.verify` (for reference) | 370,790 | Keccak-CTR variant |

The NIST overhead is **+2,842 gas (+0.77%)** vs the gas-optimized ETHFALCON variant. With the SHAKE-256 precompile available, NIST compliance has effectively no gas cost.

vs the estimated baseline `ZKNOX_falcon` pure-Yul (~2.2M gas: 1.48M for the falcon core + ~800K for SHAKE-256 in pure Solidity per the SHAKE-256 EIP draft), `ZKNOX_falcon_NVMpy` delivers approximately a **6× speedup**.

#### Component costs

| Component | Gas | Notes |
|---|---|---|
| `_hashToPointNIST_inline` kernel | ~97,000 | SHAKE-256 + 1024 rejection-sampling iterations |
| HALFMUL kernel (NTT × NTT × iNTT) | 71,587 | shared with ETHFALCON, identical |
| `_normalize` (1024 iter, pure EVM) | ~20,000 | hashed-s2*pubkey + ‖s2‖² check |

### Architecture

`ZKNOX_falcon_NVMpy` differs from `ZKNOX_ethfalcon_NVMpy` only in the hash-to-point implementation:

| | ETHFALCON | Falcon NIST |
|---|---|---|
| Hash-to-point XOF | Keccak-CTR (native SHA3 opcode) | SHAKE-256 (precompile 0x21) |
| NTT precompile | 0x20 | 0x20 (same) |
| HALFMUL pipeline | identical | identical |
| Normalize | identical | identical |
| External ABI | matches `ZKNOX_ethfalcon` | matches `ZKNOX_falcon` |

Both are NVMpy-accelerated; the choice between them comes down to whether NIST FIPS 205 compliance is required.

See **[FALCON_BENCH.md](FALCON_BENCH.md)** for the full table and methodology.

## Precompile Specification

**Address**: `0x20` (precompile) / **Opcode**: `0x4c`

### Input ABI

96-byte header followed by packed big-endian uint32 lane data:

| Offset | Size | Field | Comment |
|---|---|---|---|
| 0 | 32 | `opFlag` | Operation selector |
| 32 | 32 | `modulus/parameter` | Per-operation (see below) |
| 64 | 32 | `inIndexBit` | Bit position for input gather |
| 96 | 4×2N | `lanes` | `A[0..N-1]` then `B[0..N-1]`, big-endian uint32 |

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

## Falcon-512 NTT (low-level)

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
| KAT (ethfalcon) | 5 real signature vectors roundtrip bit-exact |

### Cross-check (precompile vs opcode)

Both implementations expose the same Solidity ABI. `make test_compare` deploys both, calls `nttForwardHash()` and `nttInverseHash()` on both, and verifies the keccak256 hashes match on the test polynomial `a[i] = (i×37+5) % 12289`.

## NTT Kernel Gas History

**CPU**: i7-1370P, calibrated gas table (AVX2, anchored to ecrecover at 3000 gas)

| Implementation | Forward | Inverse | Roundtrip | vs Pure Yul |
|---|---|---|---|---|
| Pure Yul (reference) | 427,040 | 463,695 | 890,735 | 1.0× |
| **Precompile (0x20), kernel v2** | **16,513** | **16,523** | **33,036** | **27.0×** |
| **Opcode (0x4c)** | **7,640** | **6,955** | **14,595** | **61.0×** |

Kernel-only cost; end-to-end (through the Solidity wrapper, with pack/unpack and marshalling) lives in the ethfalcon benchmark table above.

### Savings: precompile → opcode

| | Forward | Inverse | Roundtrip |
|---|---|---|---|
| Gas saved | ~8,900 | ~9,500 | ~18,400 |
| Reduction | -54% | -58% | -56% |

The opcode advantage comes from eliminating per-call overhead: no `staticcall` frame (~100 gas × ~45 calls), no 96-byte header construction, and no input data copy.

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
| AVX2 STACK | 19,786 | 20,541 | AVX2 unpack/memcpy for STACK |
| **Inlined kernel (v2)** | **16,513** | **16,523** | In-place on shared B buffer, no cross-contract |
| **Opcode + STACK** | **7,640** | **6,955** | 7-item stack, vecop_simple |

Full kernel benchmarks: **[BENCHMARKS.md](BENCHMARKS.md)** · Ethfalcon end-to-end: **[ETHFALCON_BENCH.md](ETHFALCON_BENCH.md)**

## Repository Structure

```
NVMpy/
├── Makefile
├── README.md
├── BENCHMARKS.md                        ← raw kernel benchmark tables
├── ETHFALCON_BENCH.md                   ← ethfalcon end-to-end benchmark
├── FALCON_BENCH.md                      ← Falcon NIST end-to-end benchmark
├── test_ethfalcon_nvmpy.sh              ← full ethfalcon bench harness
├── test_falcon_nvmpy.sh                 ← falcon NIST single-vector validation
├── test_falcon_nist_kat.sh              ← falcon NIST 100-vector KAT validation
├── test_h2p_nist.sh                     ← isolated hashToPointNIST validation
├── calibrate.sh                         ← benchmark kernel → generate gas table
├── gen_default_gas.sh                   ← create default gas table if absent
│
├── EIPs/
│   ├── eip-nvmpy.md                     ← NVMpy precompile EIP draft
│   └── eip-shake256.md                  ← SHAKE-256 precompile EIP draft
│
├── precompile/                          ← Go/C kernel (shared by precompile + opcode)
│   ├── contracts_vecop.go               9 ops, pure Go, 128B header, N output
│   ├── contracts_vecop_run.go           build-tag dispatch
│   ├── contracts_vecop_ckernel.go       CGO bridge to C/AVX2
│   ├── instructions_vecop.go            opcode handler
│   ├── precompile_fast.c                AVX2 kernel (Barrett reduction)
│   ├── precompile_fast.h                C header
│   ├── nvmpy_ntt_test.c                 standalone C NTT test (8 algebraic tests)
│   ├── contracts_vecop_ntt_test.go      Go NTT roundtrip (10 seeds)
│   ├── contracts_vecop_bench_test.go    Go kernel benchmarks
│   └── contracts_vecop_cbench_test.go   C/AVX2 kernel benchmarks
│
├── solidity/                            ← Foundry project (precompile path)
│   ├── src/
│   │   ├── ZKNOX_ethfalcon_NVMpy.sol         ★ ETHFALCON verifier (371K gas, Keccak-CTR)
│   │   ├── ZKNOX_NTT_NVMpy_Fast.sol           abstract: NTT primitives on packed u32
│   │   ├── ZKNOX_HashToPoint_NVMpy.sol        standalone Keccak-CTR XOF helper
│   │   ├── FalconNTT_Fwd.sol                  low-level NTT forward bench contract
│   │   ├── FalconNTT_Inv.sol                  low-level NTT inverse bench contract
│   │   ├── FalconNTT_Packed.sol               test harness + hash cross-check
│   │   ├── FalconNTT_Yul.sol                  reference: pure Yul (427K gas)
│   │   ├── falcon_nist/
│   │   │   ├── ZKNOX_falcon_NVMpy.sol         ★ NIST-compliant verifier (374K gas, SHAKE-256)
│   │   │   └── ZKNOX_HashToPoint_NIST_NVMpy.sol  standalone hashToPointNIST helper
│   │   └── baseline/                          pure-Yul references for comparison
│   │       ├── ZKNOX_ethfalcon_baseline.sol     baseline ETHFALCON (1.48M gas)
│   │       ├── ZKNOX_NTT_falcon.sol             NTT helpers
│   │       ├── ZKNOX_falcon_encodings.sol       decompress_KAT (used by KAT wrapper)
│   │       └── ...                              dependencies
│   └── test/
│       ├── ZKNOX_ethfalcon_NVMpy.t.sol         ETHFALCON test wrapper
│       ├── ZKNOX_falcon_NVMpy.t.sol            NIST single-vector test wrapper
│       └── ZKNOX_falcon_NVMpy_KATWrapper.sol   NIST 100-vector KAT decompression + verify
│
├── solidity2/                           ← opcode NTT (pure Yul, solc --strict-assembly)
│   └── src/
│       ├── FalconNTT_Fwd_Opcode.yul          forward NTT via verbatim 0x4c
│       └── FalconNTT_Inv_Opcode.yul          inverse NTT via verbatim 0x4c
│
├── falcon_port/                         ← Python cross-check + test vectors
│   ├── crosscheck_all.py                10-stage algebraic regression
│   ├── test_vectors_all.json            5 ETHFALCON KAT signatures
│   ├── test_vectors_nist_h2p.json       5 NIST hash-to-point vectors
│   ├── test_vectors_nist_falcon.json    1 NIST KAT vector (single-vec test)
│   ├── falcon512-KAT.rsp                NIST round-3 KAT submission (100 vectors)
│   └── falcon_twiddles_{fwd,inv}.hex    precomputed NTT twiddles
│
├── SHAKE/                               ← SHAKE-256 precompile (0x21) — separate EIP
│
├── test_precompile.sh                   ← low-level NTT precompile test
├── test_opcode.sh                       ← low-level NTT opcode test
├── test_compare.sh                      ← cross-check both paths
└── benchmark.sh                         ← raw C/Go kernel benchmarks
```

## Prerequisites

- Go 1.22+
- [Foundry](https://book.getfoundry.sh/getting-started/installation) (forge, cast) — for precompile path
- [solc](https://docs.soliditylang.org/en/latest/installing-solidity.html) 0.8.26+ — for opcode path (`--strict-assembly --evm-version cancun`)
- Geth source tree
- Python 3.8+ with `numpy` — for Python cross-checks

## Authors

ZKNOX — Renaud Dubois, Simon Masson

## Status

Research prototype. Gas formula and ABI are provisional. Not audited.
