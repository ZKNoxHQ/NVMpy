# Dilithium NIST FIPS 204 — NVMpy Benchmark

Verification gas consumption: **NVMpy precompile-accelerated verifier vs. pure-Yul baseline**.

Both verifiers are measured on the same NIST FIPS 204 KAT vector (ML-DSA-44, n=256, q=8380417), using `gasleft()` for accurate, on-chain gas accounting (not `eth_estimateGas` which includes the 21K intrinsic).

## Headline result

| Verifier | Full-verify gas | Speedup |
|---|---:|---:|
| Baseline (pure-Yul) | **8,586,886** | 1.00× |
| NVMpy v3.4 (Deep packed pipeline) | 3,445,125 | 2.49× |
| **NVMpy v3.5 (packed pubkey storage)** | **2,261,255** | **3.80×** |

`v3.4 → v3.5` saved **1,183,870 gas (-34.4%)** by pre-expanding `aHat` and `t1` off-chain into a flat 20544-byte packed pubkey, eliminating the runtime `expandMat`, `expandVec`, and 20× `packU32BE` calls.

## Component breakdown (gasleft measured)

| Component | Baseline | NVMpy v3.5 | Speedup |
|---|---:|---:|---:|
| **Full verify** | **8,586,886** | **2,261,255** | **3.80×** |
| 1 NTT forward | 182,406 | 119,265 † | 1.5× |
| 1 NTT inverse | 215,843 | 119,262 † | 1.8× |
| SHAKE-256 (32B out) | 228,525 | 868 | **263×** |
| SHAKE-256 (64B out) | 256,131 | 922 | **278×** |
| SHAKE-256 (256B out) | 489,301 | 976 | **501×** |
| sampleInBall | 561,270 | 29,947 | 18.7× |
| matVecProductDilithium | 1,203,513 | eliminated ‡ | — |
| vecSubMulMod (4×) | 146,704 | eliminated ‡ | — |
| useHintDilithium | 307,605 | 307,605 § | 1× |
| expandMat (decode pk.aHat) | 568,228 | eliminated ¶ | — |
| expandVec (decode pk.t1) | 134,775 | eliminated ¶ | — |

† Standalone benchmark of legacy `nttForward(uint256[])` API. In the actual verify, `nttForwardPacked(bytes)` is used which skips the uint256[] marshalling, costing approximately ~12-15K per NTT (~135K for all 9 NTTs combined).

‡ Replaced by 16× `vecMulModPacked` + 12× `vecAddModPacked` + 4× `vecSubModPacked` precompile calls (~45K total).

§ Pure-EVM, unchanged between baseline and NVMpy.

¶ Eliminated by storing aHat and t1 already expanded + packed in the SSTORE2 pubkey blob (see Architecture).

## Where the gas goes (v3.5)

| Bucket | Gas | Share |
|---|---:|---:|
| 9 NTTs (packed bytes API) | ~135K | 6% |
| 3 SHAKE-256 calls | ~32K | 1% |
| sampleInBall | ~30K | 1% |
| 12 vecMul + 12 vecAdd + 4 vecSub precompile calls | ~45K | 2% |
| **Total precompile-accelerated** | **~242K** | **11%** |
| useHintDilithium (pure EVM) | ~308K | 14% |
| dilithiumCore1 (decode hint h, unpack z, norm check) | ~922K | 41% |
| Pubkey read (SSTORE2.read 20.5KB) + 20 slice1024 | ~70K | 3% |
| Final hash chain + marshalling + miscellaneous | ~720K | 31% |
| **Total pure EVM** | **~2,020K** | **89%** |

The precompile pipeline does its job efficiently — what remains is mostly pure-EVM logic around the precompile calls. The next hotspot is **`dilithiumCore1`** (signature decode), accounting for 41% of total verify gas.

## Architecture: packed pubkey storage (v3.5)

The public key is stored in a flat 20544-byte buffer via SSTORE2:

```
[0..16384)     aHat packed (16 polys × 1024 bytes each, uint32 BE)
[16384..16448) tr (64 bytes)
[16448..20544) t1 packed (4 polys × 1024 bytes each, uint32 BE)
```

This format mirrors what `packU32BE(expand(compact_poly))` would produce on-chain, but the expansion happens **off-chain** in `extract_kat.py`. The verifier then slices polynomials directly from the raw bytes buffer, ready for the precompile MUL/ADD/SUB operations.

**Key implementation detail:** all 16 aHat slices and 4 t1 slices must be pre-allocated **before** the matVec loop. Inline slicing inside the loop triggers a memory-aliasing issue with `via_ir + optimizer`. The pre-allocation pattern matches v1's `bytes[4][4] memory aHatPacked` layout, which is what makes v3.5 work.

## Reproducing the benchmarks

```bash
# NVMpy v3.5 verifier
make bench_dilithium_nist

# Pure-Yul baseline
make bench_dilithium_baseline
```

Both targets use `gasleft()` instrumentation inside a BenchRunner contract called via `cast call`. No `eth_estimateGas` is involved, so the 21K intrinsic is not in the numbers.

## Verification

The same NIST FIPS 204 KAT vector verifies bit-exactly through both pipelines:
```bash
make test_dilithium_nist
```

## Future optimizations

1. **dilithiumCore1 in assembly** (-300K to -500K): the decode-hint-h + decode-z + norm-check pure-Yul block currently dominates pure-EVM gas at 922K. Porting to inline assembly with bit-packed parsing could halve this.
2. **useHintDilithium via precompile** (-200K maybe): could be ported to a custom precompile but the logic is branch-heavy and may not vectorize well.
3. **Final hash chain via precompile** (already done via SHAKE precompile, marginal residual).

Expected ceiling without rewriting useHint: ~1.8M gas, i.e. **~4.8× speedup vs baseline**.
