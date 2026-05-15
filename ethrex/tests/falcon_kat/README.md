# Falcon-NIST KAT runner — ethrex

End-to-end Falcon-NIST signature verification on ethrex, using both
precompiles you ported: VECOP (0x20) and SHAKE-256 (0x21).

## What This Validates

For each KAT vector from `falcon512-KAT.rsp`:

1. On-chain decompression of `pk` (public key, 0x09-tagged compressed) and
   `sm` (signed message, `[slen:2][nonce:40][message][sig]`).
2. Compact NTT pubkey computation: `ntth = NTT_Compact(NTTFW(kpub))`.
3. Compact `s2` computation: `cs2 = NTT_Compact(s2)`.
4. Full `falcon.verify(message, salt, cs2, ntth)` call, which exercises:
   - `_hashToPointNIST_inline` → SHAKE-256 at `0x21`
   - `halfMul` (NTT-accelerated negacyclic poly mul) → VECOP at `0x20`
   - Norm-bound check on `(s1, s2)`

If `verifyKAT(pk, sm, mlen)` returns `true`, the entire Falcon-NIST
verification pipeline is functional on ethrex — bit-exact equivalence
with the geth reference is implied.

## Prerequisites

1. VECOP precompile installed (zip 1)
2. SHAKE-256 precompile installed (zip 2)
3. Foundry installed (`forge`, `cast`)

## Apply

```bash
cd ~/Desktop/github/work_NVMpy
unzip ~/Downloads/falcon_kat_ethrex.zip
cd scripts/falcon_kat_ethrex
./run_falcon_kat_on_ethrex.sh                       # 1 vector (smoke)
N_MAX=10 ./run_falcon_kat_on_ethrex.sh              # 10 vectors
N_MAX=100 ./run_falcon_kat_on_ethrex.sh             # full KAT suite
```

## Expected Smoke Output

```
[OK]  RPC ready after Ns
[INFO]  Step 2: precompile sanity
[OK]    VECOP at 0x20 OK
[OK]    SHAKE-256 at 0x21 OK
[INFO]  Step 3: forge build
[OK]    Contracts compiled
[INFO]  Step 4: deploying contracts
[OK]    ZKNOX_falcon_NVMpy at 0x...
[OK]    ZKNOX_falcon_NVMpy_KATWrapper at 0x...
[INFO]  Step 5: running first 1 KAT vector(s)

  ✓ KAT #0    pk=897B  sm=691B  mlen=33   gas=<N>

─────────────────────────────────────────────────────
  Total: PASS=1  FAIL=0
  Avg gas per verify: <N>
─────────────────────────────────────────────────────
```

## Layout

```
falcon_kat_ethrex/
├── README.md
├── run_falcon_kat_on_ethrex.sh       # main runner (sanity + deploy + KAT loop)
├── parse_kat.py                       # NIST .rsp → "count mlen pk sm" lines
├── foundry/
│   ├── foundry.toml
│   ├── src/
│   │   ├── falcon_nist/
│   │   │   ├── ZKNOX_falcon_NVMpy.sol             # main verifier
│   │   │   └── ZKNOX_HashToPoint_NIST_NVMpy.sol
│   │   ├── ethfalcon/
│   │   │   └── ZKNOX_NTT_NVMpy_Fast.sol           # NTT (parent abstract contract)
│   │   └── baseline/
│   │       ├── ZKNOX_falcon_encodings.sol         # decompress_KAT
│   │       ├── ZKNOX_NTT_falcon.sol               # NTT_Compact, NTTFW_vectorized
│   │       └── ZKNOX_falcon_utils.sol
│   └── test/
│       └── ZKNOX_falcon_NVMpy_KATWrapper.sol      # test entrypoint
└── kat/
    └── falcon512-KAT.rsp                          # 100 NIST KAT vectors
```

## What Happens Per KAT Vector

```
verifyKAT(pk, sm, mlen)
    │
    ├─► decompress_KAT(pk, sm, mlen)
    │       └─► kpub_expanded, s2_expanded, salt, message
    │
    ├─► ntth = _ZKNOX_NTT_Compact(_ZKNOX_NTTFW_vectorized(kpub))
    │       └─► staticcall 0x20 (VECOP)    ← VECOP active
    │
    ├─► cs2 = _ZKNOX_NTT_Compact(s2)
    │       └─► staticcall 0x20 (VECOP)    ← VECOP active
    │
    └─► falcon.verify(message, salt, cs2, ntth)
            ├─► _hashToPointNIST_inline
            │       └─► staticcall 0x21 (SHAKE-256)   ← SHAKE active
            │
            ├─► halfMul(cs2, ntth)
            │       └─► staticcall 0x20 (VECOP)    ← VECOP active
            │
            └─► norm check on (s1, s2) → bool
```

If ANY of these fails (precompile not registered, ABI mismatch, decompression
error, wrong NTT, mismatched hash, oversized norm), `verifyKAT` returns
`false` or reverts and the script flags it `✗`.

## Performance Reading

The script prints `eth_estimateGas` per successful verify. Compare to the
geth-fork number you have from `test_falcon_nvmpy.sh` — it should be in the
same ballpark. A difference of <10% is fine pre-calibration (step 3 of the
porting plan will recalibrate VECOP gas for LEVM). Larger gaps point at a
real perf delta worth investigating.

## Going to N_MAX=100

Each verify is currently a `cast call`, so it executes in ~50-200 ms. The
full 100 vectors should take 5-20 seconds. If it's slower, the bottleneck
is likely RPC round-trip — not the precompile. Use `KEEP_RUNNING=1` and
parallelize with `xargs -P` if needed.

## Once All Pass

VECOP + SHAKE + Falcon-NIST verify end-to-end on ethrex, with the same
contracts and KAT data that work on the geth fork.

This unlocks the next step: **EIP-8141 VERIFY frame**, where the `target`
of a frame transaction is the `falcon` contract and the frame's `data` is
the Falcon signature. The plumbing is now in place.
