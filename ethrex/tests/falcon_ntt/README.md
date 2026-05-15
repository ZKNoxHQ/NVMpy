# scripts/ethrex — End-to-end Solidity Tests on Ethrex

Sibling of your existing `scripts/` folder (which targets geth). Same idea,
different client.

## What This Does

Runs the `FalconNTT_Packed` self-contained test suite (6 unit tests + gas
readings) against an ethrex dev node with the VECOP precompile active.

Validation level:
- **Bit-exact** : `nttForwardHash()` / `nttInverseHash()` output the
  keccak256 of the NTT result, deterministic for fixed input. Compare
  against the geth-fork values to confirm both clients produce the same
  NTT.
- **Functional** : `runAllTests()` does roundtrip, zero, linearity, range,
  identity, and convolution checks. If any fails, there's a divergence
  between the Solidity code and the precompile.
- **Gas** : prints `gasNttForward()` / `gasNttInverse()` for direct
  comparison with the geth numbers (~16,513 fwd, ~16,523 inv).

## Prerequisites

1. Steps 1 + 2 of the porting plan applied (VECOP at 0x20 on ethrex)
2. Foundry installed (`forge`, `cast` on PATH)
3. (Optional) AVX2 build of ethrex — the script enables `vecop_avx2` by
   default

## Quick Start

```bash
cd ~/Desktop/github/work_NVMpy
unzip ~/Downloads/falcon_on_ethrex_scripts.zip
cd scripts/ethrex
./run_falcon_ntt_on_ethrex.sh
```

The script:
1. Starts `ethrex --dev --features vecop_avx2`
2. Sanity-checks VECOP at 0x20 with an ADD staticcall
3. Builds the Solidity sources (`forge build`)
4. Deploys `FalconNTT_Packed` to the dev node
5. Calls `runAllTests()` — should return `"ALL PACKED NTT TESTS PASSED"`
6. Calls each test individually for granular confirmation
7. Reads gas costs and prints hashes for cross-check
8. Cleans up (kills ethrex)

## Options

```bash
# Use pure-Rust kernel instead of AVX2
FEATURES="" ./run_falcon_ntt_on_ethrex.sh

# Leave ethrex running after tests (deploy address printed)
KEEP_RUNNING=1 ./run_falcon_ntt_on_ethrex.sh

# Custom ethrex path
ETHREX_DIR=/path/to/ethrex ./run_falcon_ntt_on_ethrex.sh

# Custom funded key (default is private_keys_l1.txt[0])
DEPLOYER_KEY=0x... ./run_falcon_ntt_on_ethrex.sh
```

## Expected Output

```
[OK]  RPC ready after Ns
[OK]  VECOP responds correctly at 0x20
[OK]  Solidity contracts compiled
[OK]  Deployed at 0x...
[OK]  ALL PACKED NTT TESTS PASSED
[OK]  testRoundtrip       = true
[OK]  testZero            = true
[OK]  testLinearity       = true
[OK]  testRange           = true
[OK]  testPolyMulIdentity = true
[OK]  testConvolution     = true

Forward NTT gas:  ~16513
Inverse NTT gas:  ~16523

forward: 0x...
inverse: 0x...
```

## What's in the Foundry Project

```
scripts/ethrex/foundry/
├── foundry.toml
└── src/
    └── falcon/
        ├── FalconNTT_Fwd.sol
        ├── FalconNTT_Inv.sol
        ├── FalconNTT_Packed.sol  ← entry point (test runner)
        └── FalconNTT_Yul.sol
```

Self-contained — no external imports, no NIST KAT vectors. The test
vectors are baked into `FalconNTT_Packed.sol` (`_testPoly()` and friends),
so as long as the precompile produces bit-exact output, the tests pass.

## Cross-checking Against Geth

If you've already run this on geth, the gas numbers and hashes should be
**identical**. The precompile is bit-exact (we cross-checked Rust↔AVX2 with
21 tests in step A). The Solidity code is byte-identical (same files). So
any divergence between geth and ethrex would be a bug in one of the
clients' EVMs, not in VECOP itself.

If `nttForwardHash()` returns the same value on both → mission accomplished:
**VECOP works identically on ethrex and geth, and the Falcon NTT contract
runs unchanged on both**.

## Adding More Tests

For the full Falcon signature verification (with NIST KAT vectors), you'd
need:
- The `falcon_nist/` Solidity sources (provided in the zip but not deployed
  by default — too many dependencies, requires the KAT loader)
- Real NIST KAT vectors (not in this package)

That's the natural next step once 8141 frame txs are wired up — at that
point a VERIFY frame's target will be `ZKNOX_falcon_NVMpy.verify(...)`
called with a Falcon signature passed in calldata. The full signature
verifier already exists in `src/falcon_nist/` — just needs deployment and
test vectors.
