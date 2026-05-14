# Dilithium NIST FIPS 204 verification via NVMpy

NIST FIPS 204 (ML-DSA-44) compliant Dilithium signature verification,
accelerated by the NVMpy precompile pair:
- **VECOP precompile (0x20)** for the modular vector arithmetic
- **SHAKE-256 precompile (0x21)** for the NIST hash-to-point and challenge XOF

The contract `ZKNOX_dilithium_NVMpy` is a drop-in replacement for `ZKNOX_dilithium`
from the dilithium-baseline: same external `ISigVerifier.verify` ABI, same KAT
result, but `external view` instead of `external pure` (precompile staticcalls
require `view`).

## Compliance result

```
🎯 Dilithium NIST FIPS 204 KAT vector validated bit-exactly
   Source: hardcoded vector extracted from dilithiumKATS_t.sol (FIPS 204 KAT)
```

## Main result

| Verifier | Execution gas | vs baseline |
|---|---|---|
| Baseline `ZKNOX_dilithium` (pure-Yul) | **8,586,886** | 1.00× |
| `ZKNOX_dilithium_NVMpy.verify` | **3,445,125** | **2.49×** |

A 60% gas reduction (5.14M gas saved per verify), entirely from routing the
modular arithmetic to the precompile and SHAKE-256 to the SHAKE precompile.

## Component-level breakdown

Measured via `BenchRunnerDilithium{Baseline,NVMpy}` with `gasleft()` deltas:

| Component | Baseline gas | NVMpy gas | Δ | Speedup |
|---|---:|---:|---:|---:|
| **Full verify** | **8,586,886** | **3,445,125** | **−5,141,761** | **2.49×** |
| NTT forward × 1 | 182,406 | 119,306 † | −63,100 | 1.53× |
| NTT inverse × 1 | 215,843 | 119,303 † | −96,540 | 1.81× |
| SHAKE-256 (32B out) | 228,525 | 832 | −227,693 | **274.6×** |
| SHAKE-256 (64B out) | 256,131 | 886 | −255,245 | **289.1×** |
| SHAKE-256 (256B out) | 489,301 | 940 | −488,361 | **520.5×** |
| sampleInBall (incl. SHAKE) | 561,270 | 29,887 | −531,383 | 18.8× |
| useHintDilithium | 307,605 | 307,605 ‡ | 0 | 1.00× |
| matVecProductDilithium | 1,203,513 | n/a ‖ | — | — |
| vecSubMulMod (4 entries) | 36,676 | n/a ‖ | — | — |
| expandMat + expandVec | 703,003 | 703,003 ‡ | 0 | 1.00× |

† Standalone NTT cost via the legacy `uint256[]` API. The verify itself uses the
**packed bytes** API (`nttForwardPacked` / `nttInversePacked`) which is ~10×
faster (~12K-15K gas per NTT, accumulated savings of ~870K gas).

‡ `useHintDilithium` and `expandMat`/`expandVec` operate on `uint256[][]`
structures and currently call the same pure-Yul baseline routines.

‖ Replaced by 4 × `vecMulModPacked` + 3 × `vecAddModPacked` + 1 × `vecSubModPacked`
per matrix row via precompile 0x20. Aggregate cost reduced from 1.21M+ to ~30K gas.

## Architecture

### Three-precompile pipeline

`ZKNOX_dilithium_NVMpy.verify(pk, m, signature, ctx)` runs the following
verification flow entirely on-chain:

```
┌──────────────────────────────────────────────────────────────┐
│  dilithiumCore1 (pure Yul: decode hint h, response z,        │
│                  check ‖z‖_∞ < γ₁-β, h hamming weight ≤ ω)    │
└──────────────────────────────────────────────────────────────┘
                              │
                              ▼
┌──────────────────────────────────────────────────────────────┐
│  sampleInBallNistView (SHAKE-256 via precompile 0x21)        │
│    → staticcall(0x21, [mode=256 | outLen=256 | c̃])           │
│    → rejection sampling on bytes, tau=39 nonzero entries      │
│    → 256 × Zq coefficients (sparse ternary polynomial c)      │
└──────────────────────────────────────────────────────────────┘
                              │
                              ▼
┌──────────────────────────────────────────────────────────────┐
│  cNtt = nttForward(c)         (1 NTT via VECOP precompile)   │
│  z[i] = nttForwardPacked(z[i])  (4 NTTs in packed bytes)     │
└──────────────────────────────────────────────────────────────┘
                              │
                              ▼
┌──────────────────────────────────────────────────────────────┐
│  dilithiumCore2ViewPacked: compute w' = A·z - c·t1            │
│    For each row i in [0..3]:                                  │
│      acc = vecMulModPacked(aHat[i][0], z[0])                  │
│      acc = vecAddModPacked(acc, vecMulModPacked(...))   × 3   │
│      ct1 = vecMulModPacked(c, t1[i])                          │
│      diff = vecSubModPacked(acc, ct1)                         │
│      result[i] = nttInversePacked(diff)                       │
│  → 16 × MUL + 12 × ADD + 4 × SUB + 4 × inverse NTT, all       │
│    routed through precompile 0x20 on packed uint32 BE bytes   │
└──────────────────────────────────────────────────────────────┘
                              │
                              ▼
┌──────────────────────────────────────────────────────────────┐
│  useHintDilithium (pure Yul)                                  │
│    → apply hint corrections, pack into challenge bytes w'    │
└──────────────────────────────────────────────────────────────┘
                              │
                              ▼
┌──────────────────────────────────────────────────────────────┐
│  Final: SHAKE-256 hashes via precompile 0x21                  │
│    mu = SHAKE(tr || M', 64B)                                  │
│    c̃' = SHAKE(mu || w', 32B)                                  │
│    Compare c̃' == c̃                                            │
└──────────────────────────────────────────────────────────────┘
```

### Where the savings come from

The 5.14M gas savings split (estimated):

| Source | Estimated gas saved |
|---|---:|
| SHAKE-256 via precompile (3 calls) | ~1,000K |
| sampleInBall (largely SHAKE-driven) | ~530K |
| 9 NTTs via VECOP, packed bytes API | ~1,650K |
| matVecProductDilithium → vecMulMod precompile | ~1,200K |
| vecSubMulMod → vecSub + vecMul precompile | ~140K |
| **Total** | **~4,500K** |

(Difference vs full 5.14M: refactoring side-effects and shared overhead reductions.)

## Reproducing

### Single KAT vector verify + bench

```bash
make test_dilithium_nist      # Validates the KAT vector, ~3.5M gas verify
make bench_dilithium_nist     # Component-level breakdown (NVMpy)
make bench_dilithium_baseline # Component-level breakdown (pure-Yul baseline)
```

Both bench targets emit a structured table that can be diffed.

## Key files

```
solidity/src/
  dilithium_nist/
    ZKNOX_dilithium_NVMpy.sol           ★ NIST-compliant verifier
    ZKNOX_dilithium_core_NVMpy.sol      dilithiumCore2View (legacy) + ViewPacked (optim)
    ZKNOX_NTT_dilithium_NVMpy.sol       abstract: nttFwView / nttFwViewPacked
    ZKNOX_SampleInBall_NVMpy.sol        sampleInBallNistView via SHAKE 0x21
    ZKNOX_shake_NVMpy.sol               shake256 wrappers via 0x21
    ZKNOX_packed_helpers.sol            packU32BE / unpackU32BE / vecMul/Add/Sub
    KatRunnerDilithiumNVMpy.sol         deploy harness for KAT testing
    BenchRunnerDilithiumNVMpy.sol       component-level bench
  dilithium/
    DilithiumNTT_Fwd.sol                w/ nttForwardPacked entrypoint
    DilithiumNTT_Inv.sol                w/ nttInversePacked entrypoint
  dilithium_baseline/
    ZKNOX_dilithium.sol                 reference pure-Yul verifier
    ZKNOX_dilithium_core.sol            dilithiumCore1 (pure decode-only)
    ZKNOX_dilithium_utils.sol           expandMat / expandVec / matVec / vecSubMul
    ZKNOX_hint.sol                      useHintDilithium
    ZKNOX_NTT_dilithium.sol             pure-Yul nttFw / nttInv (reference)
    ZKNOX_SampleInBall.sol              reference sampleInBallNist
    ZKNOX_shake.sol                     reference pure-EVM SHAKE-256
    BenchRunnerDilithiumBaseline.sol    component-level bench

scripts/
  test_dilithium_nist.sh                KAT verifier (deploys + cast call)
  bench_dilithium_nist.sh               NVMpy bench runner
  bench_dilithium_baseline.sh           baseline bench runner
  extract_kat.py                        parse + ABI-encode KAT data
```

## Notes

### Mutability change

The original `ZKNOX_dilithium.verify` is `external pure`. The NVMpy port is
`external view` because Solidity 0.8.x forbids `staticcall` inside `pure`
functions. This matches the ETHFALCON precedent (`ZKNOX_ethfalcon_NVMpy` is
also `view`) and is a documented breaking change.

### EIP-3860 and deploy strategy

`KatRunnerDilithiumNVMpy.sol` deploys minimally (~5KB bytecode). The 4 helper
contracts (DilithiumNTT_Fwd, _Inv, ZKNOX_dilithium_NVMpy, KatRunner) are
deployed individually via `cast send`, then KAT data (pubkey 22336B, sig
2420B, msg 33B) is loaded via setters. This avoids both the 49152-byte
EIP-3860 initcode limit and the 11.5M dev block gas limit.

### Why bench via `cast call`, not `forge test`

`forge test --fork-url` executes opcodes locally in revm, which doesn't know
about the custom precompiles at 0x20 and 0x21 — they return `ok=true` with
zero bytes. Using `cast call --rpc-url $RPC` routes the call through geth,
where the precompiles are properly registered.
