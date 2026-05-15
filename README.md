# NVMpy — Numeric Vector Modular Processing (y)utility

NVMpy is an EVM extension providing hardware-accelerated modular vector arithmetic for post-quantum cryptography on-chain. Two implementations:

- **Precompile** at address `0x20` — `staticcall`-based, pure Go / C+AVX2 kernel
- **Opcode** `0x4c` — inline EVM instruction, C/AVX2 kernel via CGO

Both implement the same 9-operation spec (ADD, SUB, MUL, DOT, PERMUTE, WHERE, REPEAT, RESHAPE, STACK). The Falcon-512 NTT kernel runs at **16.5K gas forward / 16.5K inverse** (precompile, isolated kernel) down from **427K / 464K** in pure Yul.

At the signature level, NVMpy accelerates a full ETHFALCON verification from **1.48M gas (pure Yul)** down to **371K gas (NVMpy precompile)** — a **3.99× end-to-end speedup**.

A **NIST FIPS 205 compliant** variant `ZKNOX_falcon_NVMpy` is also provided (using SHAKE-256 via the precompile at `0x21`). It validates against all 100 official NIST round-3 KAT vectors at **374K gas per verification** — only +0.77% over ETHFALCON, despite being fully NIST-compliant.

The same precompiles have been ported to **[lambdaclass/ethrex](https://github.com/lambdaclass/ethrex)** (Rust EVM client, branch `eip-8141-devnet`). End-to-end Falcon-NIST verification matches geth within 5% per component — see **[ethrex/README.md](ethrex/README.md)**.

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
make test_falcon_ethrex      # Falcon-NIST verify end-to-end on ethrex (Rust client)
make clean                   # remove build artifacts
make GETH_DIR=~/my-geth ...  # override geth path (default: ~/go-ethereum)
```

### Ethrex integration (alternative client)

The Rust port targets [lambdaclass/ethrex](https://github.com/lambdaclass/ethrex)
(branch `eip-8141-devnet`). VECOP (`0x20`) and SHAKE-256 (`0x21`) are
ported with the same ABI and gas semantics as the geth fork; end-to-end
Falcon-NIST verification matches geth within 5% per component.

```bash
ethrex/precompiles/vecop/create_vecop_fork_ethrex.sh           # step 1
ethrex/precompiles/vecop_avx2/create_vecop_fork_ethrex_avx2.sh # step 2 (AVX2)
ethrex/precompiles/shake/create_shake_precompile_ethrex.sh     # SHAKE-256
ethrex/tests/falcon_kat/run_falcon_kat_on_ethrex.sh            # E2E KAT
```

Full guide: **[ethrex/README.md](ethrex/README.md)**.

## ETHFALCON Verification Benchmark

The full signature-verification pipeline (hash-to-point + HALFMUL + normalize) has been ported from the reference [ZKNOX `ZKNOX_ethfalcon.sol`](https://github.com/ZKNoxHQ/falcon) to use the NVMpy precompile. The Solidity contract `ZKNOX_ethfalcon_NVMpy` is a **drop-in replacement** with an identical `verify(bytes, bytes, uint256[], uint256[])` ABI.

### Reproducing

```bash
# Requires: geth source tree at ~/go-ethereum, forge, cast, jq, python3
make test_ethfalcon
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
make test_falcon_nist
# 🎯 NIST FIPS 205 compliance: ALL 100/100 vectors validated
```

Every signature in `falcon512-KAT.rsp` (100 vectors covering message lengths from 33 to ~1700 bytes) verifies correctly through `ZKNOX_falcon_NVMpy`, with bit-exact equivalence to the reference pure-Yul `ZKNOX_falcon`.

### Reproducing

```bash
# Quick: single vector validation + gas bench
make test_falcon

# Full: 100 NIST KAT vectors (~5–7 min)
make test_falcon_nist
```

Both scripts require both precompiles installed in geth — easiest is to first run `make test_ethfalcon` (installs VECOP 0x20), then `make test_falcon` (adds SHAKE-256 0x21), then `make test_falcon_nist` for full validation.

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

## Ethrex Port (Rust EVM client)

A complete port of the NVMpy precompile infrastructure to
[lambdaclass/ethrex](https://github.com/lambdaclass/ethrex), the Rust
client targeted by the EIP-8141 (frame transactions / account
abstraction) devnet.

### Status

| Component | Validation |
|---|---|
| VECOP @ 0x20 — pure Rust kernel | 9 unit + 5 integration tests |
| VECOP @ 0x20 — AVX2 FFI to `precompile_fast.c` | 21 bit-exact Rust↔AVX2 cross-checks |
| SHAKE-256 @ 0x21 via the `sha3` crate | 11 tests incl. 4 NIST FIPS 202 vectors |
| Falcon-NIST `verify()` end-to-end (KAT #0) | ✓ 365,302 execution gas (matches geth ±5%) |

### Architecture

The Rust port mirrors the geth integration:

| Layer | geth path | ethrex path |
|---|---|---|
| C/AVX2 kernel | `precompile/precompile_fast.c` | shared (copied by step 2 script) |
| Pure-fallback kernel | Go (`vecOpKernelGo`) | Rust (`kernel_general` in `vecop.rs`) |
| Gas table | `vecop_gas_table.go` | `vecop_gas.rs` (verbatim port) |
| Registration | `contracts.go` (PrecompiledContractsOsaka) | `precompiles.rs` (PRECOMPILES static) |
| Build gate | build tag `vecop_avx2` | Cargo feature `vecop_avx2` |
| Runtime dispatch | always-on if built with tag | `is_x86_feature_detected!("avx2")` |

### Apply (assumes ethrex at `~/Desktop/github/ethrex`, branch `eip-8141-devnet`)

```bash
# 1. VECOP base (pure Rust)
ethrex/precompiles/vecop/create_vecop_fork_ethrex.sh

# 2. AVX2 fast path (shares precompile_fast.c with the geth fork)
ethrex/precompiles/vecop_avx2/create_vecop_fork_ethrex_avx2.sh
ethrex/precompiles/vecop_avx2/avx2_cross_check_tests/extend_avx2_xcheck.sh

# 3. SHAKE-256
ethrex/precompiles/shake/create_shake_precompile_ethrex.sh

# 4. Validation
ethrex/precompiles/vecop/test_ethrex.sh                          # smoke VECOP
ethrex/precompiles/shake/test_shake_ethrex.sh                    # smoke SHAKE+VECOP
ethrex/tests/falcon_ntt/run_falcon_ntt_on_ethrex.sh              # NTT 6 tests
ethrex/tests/falcon_kat/run_falcon_kat_on_ethrex.sh              # KAT verifyKAT
ethrex/tests/falcon_kat/bench_verify_direct.sh                   # bench verify direct
```

All scripts are idempotent (`--check` dry-run, `--undo` revert via git).

The `make test_falcon_ethrex` target runs the full ethrex KAT validation
(equivalent to `test_falcon` but on the Rust client), and is included as
the last step of `make all`.

### Apple-to-apple bench vs geth (KAT #0, single vector)

| Component | geth | ethrex | Delta |
|---|---|---|---|
| `verify(...)` execution gas | ~366K | 365,302 | identical |
| `gasNttFwdPacked` | ~19K | 19,128 | identical |
| `gasNttInvPacked` | ~19K | 19,144 | identical |
| `gasHashToPoint` (real KAT) | ~99K | 99,215 | identical |
| `gasHalfMulKernel` (real KAT) | ~74K | 74,117 | identical |

The full table is identical at the gas-table level (the Rust port is
verbatim from `vecop_gas_table.go`), so per-component costs are bit-equal
to the geth fork. The only difference is the runtime overhead (Solidity
between staticcalls), which is dictated by the EVM spec — same Osaka
fork rules apply.

### Next: EIP-8141 Falcon AA

With both precompiles validated and Falcon-NIST verifying end-to-end,
the next step is a wallet smart contract that consumes Falcon signatures
through a VERIFY frame in an EIP-8141 transaction. See ethrex
`eip-8141-devnet` branch for the frame transaction support.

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


## Dilithium NTT (FIPS 204)

`DilithiumNTT_Packed` provides the Dilithium signature scheme's NTT (N=256, q=8380417, ZETA=1753) accelerated by the VECOP precompile. Cross-validated bit-exact against a Python reference, against the pure-Yul `DilithiumNTT_Yul`, and against textbook FIPS 204 algorithm 35/36.

| NTT | Pure Yul | VECOP | Speedup |
|---|---|---|---|
| Forward | 196,753 | **12,046** | **16.33×** |
| Inverse | 215,199 | **12,037** | **17.88×** |

Same OPT 1 / OPT 2 / OPT 3 optimizations as Falcon, scaled to N=256 / LOGN=8. n_inv fusion (`[0x7f6021, 0xb662]`) at s=7. Buffer: 8,384 bytes.

```bash
make test_dilithium    # 15/15 tests, hash cross-checked against Python reference
```

See **[BENCHMARKS.md](BENCHMARKS.md)** for details.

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
├── PROGRESS.md                          ← session notes, API invariants
├── BENCHMARKS.md                        ← raw kernel benchmark tables
├── ETHFALCON_BENCH.md                   ← ethfalcon end-to-end benchmark
├── FALCON_BENCH.md                      ← Falcon NIST end-to-end benchmark
├── OPTIMIZATIONS.md                     ← OPT 1/2/3 design notes
├── nvmpy_env.sh                         ← AVX2 detection, env vars
│
├── eips/
│   ├── eip-nvmpy.md                     ← NVMpy precompile EIP draft
│   └── eip-shake256.md                  ← SHAKE-256 precompile EIP draft
│
├── precompile/                          ← Go/C kernel (production VECOP 0x20)
│   ├── contracts_vecop.go               parser (96-byte header) + Go ref kernel
│   ├── contracts_vecop_run.go           Run wrapper (!vecop_avx2 build tag)
│   ├── contracts_vecop_run_avx2.go      Run wrapper (vecop_avx2 build tag)
│   ├── contracts_vecop_ckernel.go       CGO bindings → vecop_simple
│   ├── vecop_gas_table.go               gas lookup table
│   ├── precompile_fast.c                AVX2 kernel (Barrett reduction)
│   ├── precompile_fast.h
│   ├── tests/                           Go + C unit/bench tests
│   └── calibration/                     gas calibration scripts
│
├── opcode/                              ← OPCODE 0x4c path (alternative)
│   ├── instructions_vecop.go            opcode handler
│   ├── precompile_fast.c                C kernel (opcode variant with scatter)
│   ├── precompile_fast.h
│   ├── integrate_vecop.sh               geth integration script
│   └── solidity/
│       ├── FalconNTT_Fwd_Opcode.yul     forward NTT via verbatim 0x4c
│       └── FalconNTT_Inv_Opcode.yul     inverse NTT via verbatim 0x4c
│
├── shake/                               ← SHAKE-256 precompile (0x21)
│   ├── contracts_shake.go
│   ├── shake_avx2.c
│   └── ...
│
├── solidity/                            ← Foundry project (precompile path)
│   ├── src/
│   │   ├── falcon/                      Falcon NTT contracts (N=512, q=12289)
│   │   │   ├── FalconNTT_Fwd.sol
│   │   │   ├── FalconNTT_Inv.sol
│   │   │   ├── FalconNTT_Packed.sol
│   │   │   └── FalconNTT_Yul.sol        reference: pure Yul (427K gas)
│   │   ├── dilithium/                   Dilithium NTT contracts (N=256, q=8380417)
│   │   │   ├── DilithiumNTT_Fwd.sol
│   │   │   ├── DilithiumNTT_Inv.sol
│   │   │   ├── DilithiumNTT_Packed.sol
│   │   │   └── DilithiumNTT_Yul.sol
│   │   ├── ethfalcon/                   ETHFALCON verifier (371K gas, Keccak-CTR)
│   │   │   ├── ZKNOX_ethfalcon_NVMpy.sol
│   │   │   ├── ZKNOX_HashToPoint_NVMpy.sol
│   │   │   └── ZKNOX_NTT_NVMpy_Fast.sol
│   │   ├── falcon_nist/                 NIST FIPS 205 verifier (374K gas, SHAKE-256)
│   │   │   ├── ZKNOX_falcon_NVMpy.sol
│   │   │   └── ZKNOX_HashToPoint_NIST_NVMpy.sol
│   │   ├── baseline/                    pure-Yul references
│   │   │   └── ZKNOX_*.sol
│   │   └── debug/                       test instrumentation contracts
│   │       ├── CompareVecopYul.sol
│   │       ├── SingleVecopCall.sol
│   │       ├── VecOpBench.sol
│   │       └── Chain8.sol
│   └── test/                            foundry .t.sol tests
│       ├── DilithiumPackedBench.t.sol
│       ├── ZKNOX_ethfalcon_NVMpy.t.sol
│       ├── ZKNOX_falcon_NVMpy.t.sol
│       └── ZKNOX_falcon_NVMpy_KATWrapper.sol
│
├── reference/                           ← Python NTT references & test vector generators
│   ├── ntt_reference.py
│   ├── ntt_numpy_crosscheck.py
│   ├── ntt_optimized_check.py
│   └── falcon_port/                     scripts for regenerating Falcon tables
│
├── kat/                                 ← Known-Answer Test vectors
│   ├── falcon512-KAT.rsp                NIST round-3 KAT submission (100 vectors)
│   ├── test_vectors_all.json            5 ETHFALCON KAT signatures
│   ├── test_vectors_nist_h2p.json       5 NIST hash-to-point vectors
│   ├── test_vectors_nist_falcon.json    1 NIST KAT vector (single-vec test)
│   ├── ZKNOX_falcon_NVMpy_KATWrapper.sol
│   └── ZKNOX_falcon_encodings.sol       decompress_KAT (from falcon repo)
│
├── scripts/                             ← test_*.sh / bench_*.sh / run_*.sh (geth)
│   ├── test_precompile.sh               Falcon NTT via precompile 0x20
│   ├── test_dilithium.sh                Dilithium NTT via precompile 0x20
│   ├── test_opcode.sh                   Falcon NTT via opcode 0x4c
│   ├── test_compare.sh                  precompile vs opcode cross-check
│   ├── test_ethfalcon_nvmpy.sh          ETHFALCON full verifier
│   ├── test_falcon_nvmpy.sh             Falcon NIST single vector
│   ├── test_falcon_nist_kat.sh          Falcon NIST 100 KAT vectors
│   ├── benchmark.sh                     raw kernel benchmarks
│   ├── calibrate.sh                     gas calibration
│   └── ...
│
└── ethrex/                              ← Rust precompile port for lambdaclass/ethrex
    ├── README.md                        order of application + status
    ├── precompiles/
    │   ├── vecop/                       step 1 — pure-Rust VECOP (0x20)
    │   ├── vecop_avx2/                  step 2 — AVX2 FFI binding to precompile_fast.c
    │   └── shake/                       SHAKE-256 (0x21) via the sha3 crate
    └── tests/
        ├── falcon_ntt/                  FalconNTT_Packed end-to-end (6 tests)
        └── falcon_kat/                  Falcon-NIST KAT runner + bench_verify_direct
```

## VECOP API (production format)

- **Header**: 96 bytes = `[opFlag(32) | mod/parameter(32) | inIndexBit(32)]`
- **Input**: 8×N bytes (2N lanes × 4 bytes BE) following the header
- **Output**: 4×N bytes (N entries × 4 bytes BE)
- **N derivation**: `N = (input_length - 96) / 8`

No outBit field — output uses identity gather (outBit = log2(N) implicit). For NTT butterflies, the caller assembles the final layout via STACK calls.


## Prerequisites

- Go 1.22+
- [Foundry](https://book.getfoundry.sh/getting-started/installation) (forge, cast) — for precompile path
- [solc](https://docs.soliditylang.org/en/latest/installing-solidity.html) 0.8.26+ — for opcode path (`--strict-assembly --evm-version cancun`)
- Geth source tree
- Python 3.8+ with `numpy` — for Python cross-checks
- Rust 1.90+ and [lambdaclass/ethrex](https://github.com/lambdaclass/ethrex) source tree — for the ethrex port (optional)

## Authors

ZKNOX — Renaud Dubois, Simon Masson

## Status

Research prototype. Gas formula and ABI are provisional. Not audited.

## Dilithium NIST FIPS 204 verifier (NVMpy v3.5)

NVMpy port of Dilithium ML-DSA-44 verification using precompiles 0x20 (VECOP)
and 0x21 (SHAKE-256), with packed pubkey storage:

| Verifier | Gas | Speedup |
|---|---:|---:|
| Baseline (pure-Yul) | 8,586,886 | 1.00× |
| NVMpy v3.4 | 3,445,125 | 2.49× |
| **NVMpy v3.5** | **2,261,255** | **3.80×** |

See `DILITHIUM_BENCH.md` for the full component breakdown and architecture notes.

```bash
# Run the NIST FIPS 204 KAT
make test_dilithium_nist

# Run the gasleft-instrumented benchmark
make bench_dilithium_nist
```
