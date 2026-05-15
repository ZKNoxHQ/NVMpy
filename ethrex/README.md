# NVMpy — Ethrex Integration

Rust port of the NVMpy precompiles for [lambdaclass/ethrex](https://github.com/lambdaclass/ethrex),
mirroring the geth integration in `../precompile/` and `../scripts/`.

Sibling to:
- `../precompile/` — Go/C kernel for geth (production VECOP 0x20)
- `../shake/` — Go/C kernel for geth (SHAKE-256 0x21)
- `../scripts/` — geth orchestration scripts

## Layout

```
ethrex/
├── README.md                            (this file)
├── precompiles/
│   ├── vecop/                           Step 1: pure-Rust VECOP (0x20)
│   │   ├── create_vecop_fork_ethrex.sh
│   │   ├── src/{vecop,vecop_gas}.rs
│   │   ├── tests/vecop_integration_test.rs
│   │   ├── scripts/patch_precompiles.py
│   │   ├── docs/BENCHMARKING.md
│   │   └── test_ethrex.sh               smoke test
│   ├── vecop_avx2/                      Step 2: AVX2 binding (shared C with geth fork)
│   │   ├── create_vecop_fork_ethrex_avx2.sh
│   │   ├── build.rs
│   │   ├── src/vecop_ffi.rs
│   │   ├── scripts/{patch_levm_cargo,patch_vecop_rs}.py
│   │   └── avx2_cross_check_tests/      21 exhaustive Rust=AVX2 tests
│   └── shake/                           SHAKE-256 (0x21)
│       ├── create_shake_precompile_ethrex.sh
│       ├── src/shake_precompile.rs
│       ├── scripts/patch_precompiles_for_shake.py
│       └── test_shake_ethrex.sh         smoke test
└── tests/
    ├── falcon_ntt/                      FalconNTT_Packed 6 self-contained tests
    │   ├── run_falcon_ntt_on_ethrex.sh
    │   └── foundry/                     FalconNTT_{Fwd,Inv,Packed,Yul}.sol
    └── falcon_kat/                      Falcon-NIST KAT verification
        ├── run_falcon_kat_on_ethrex.sh  verifyKAT(pk, sm, mlen) loop
        ├── bench_verify_direct.sh       apple-to-apple bench vs geth
        ├── parse_kat.py                 NIST .rsp parser
        ├── foundry/                     ZKNOX_falcon_NVMpy + dependencies
        └── kat/                         falcon512-KAT.rsp + test_vectors_nist_falcon.json
```

## Apply Order

```bash
# Step 1: VECOP base
ethrex/precompiles/vecop/create_vecop_fork_ethrex.sh

# Step 2: AVX2 fast path
ethrex/precompiles/vecop_avx2/create_vecop_fork_ethrex_avx2.sh
ethrex/precompiles/vecop_avx2/avx2_cross_check_tests/extend_avx2_xcheck.sh

# Step 3: SHAKE-256
ethrex/precompiles/shake/create_shake_precompile_ethrex.sh
```

Each script supports `--check` (dry-run) and `--undo` (git checkout).

## Validation

```bash
# Smoke tests (RPC eth_call to 0x20 / 0x21)
ethrex/precompiles/vecop/test_ethrex.sh
ethrex/precompiles/shake/test_shake_ethrex.sh

# End-to-end Solidity tests
ethrex/tests/falcon_ntt/run_falcon_ntt_on_ethrex.sh
ethrex/tests/falcon_kat/run_falcon_kat_on_ethrex.sh

# Apple-to-apple bench against geth
ethrex/tests/falcon_kat/bench_verify_direct.sh

# Or via the top-level Makefile:
make test_falcon_ethrex   # runs both KAT runner and bench_verify_direct
```

## Default Paths

Override via env vars or first positional arg:
- `ETHREX_DIR=~/Desktop/github/ethrex` — ethrex source tree (branch `eip-8141-devnet`)
- `GETH_PRECOMPILE_DIR=$REPO/precompile` — C source for the shared AVX2 kernel

## Status

| Component | Tests |
|---|---|
| VECOP pure-Rust | 9 unit + 5 integration |
| VECOP AVX2 | 1 cross-check + 21 exhaustive cross-checks |
| SHAKE-256 | 11 (4 NIST FIPS 202 vectors) |
| Falcon NTT_Packed E2E | 6 (roundtrip, zero, linearity, range, identity, convolution) |
| Falcon-NIST `verify()` E2E | KAT #0 verified, 365,302 execution gas (geth-equivalent) |

## Apple-to-apple Bench vs geth (KAT #0)

| Component | geth | ethrex | Delta |
|---|---|---|---|
| `verify(...)` execution gas | ~366K | 365,302 | identical |
| `gasNttFwdPacked` | ~19K | 19,128 | identical |
| `gasNttInvPacked` | ~19K | 19,144 | identical |
| `gasHashToPoint` (real KAT) | ~99K | 99,215 | identical |
| `gasHalfMulKernel` (real KAT) | ~74K | 74,117 | identical |

The gas table is portded verbatim from `vecop_gas_table.go`, so
per-component costs are bit-equal to the geth fork.

## Next: EIP-8141 Falcon AA

With VECOP + SHAKE + Falcon-NIST verifying end-to-end, the next step is
a Falcon-signed account abstraction wallet via EIP-8141 frame
transactions (the very feature ethrex's `eip-8141-devnet` branch
provides).

## Authors

ZKNOX — Renaud Dubois, Simon Masson
