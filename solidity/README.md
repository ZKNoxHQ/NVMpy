# VECOP Precompile — Forge Test Suite

Solidity tests for the VECOP precompile (`0x20`) running against a patched geth fork.

Forge simulates against the local geth node via `--fork-url`, so the precompile
is available without on-chain deployment.

## Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation) (`forge`)
- Go 1.22+ (to build geth)
- Patched geth with VECOP precompile (from `vecop_fork/`)

## Quick start

```bash
./run_forge_tests.sh ~/go-ethereum
```

Builds geth, starts `--dev` node, installs forge-std, compiles, runs tests, stops geth.

## Manual

```bash
# Terminal 1: start patched geth
cd ~/go-ethereum
go build ./cmd/geth
./build/bin/geth --dev --http --http.api eth,net,web3

# Terminal 2: forge tests
cd vecop-forge/
forge install foundry-rs/forge-std --no-commit
forge test --fork-url http://127.0.0.1:8545 -vvv
```

## Test vectors

| Test | Op | N | Mod | Expected |
|------|-----|-----|-----|----------|
| BasicAdd | ADD | 4 | 0 | [1,2,3,4]+[10,20,30,40]=[11,22,33,44] |
| MulMod | MUL | 2 | 998244353 | 500M×3=501755647, 700M×4=803511294 |
| SubMod | SUB | 2 | 100 | 10-20=90, 50-30=20 |
| Dot | DOT | 4 | 0 | 1×5+2×6+3×7+4×8=70 |
| SubNoMod | SUB | 1 | 0 | 10-20=0xFFFFFFF6 |
| LargeN | MUL | 256 | 998244353 | spot-check 4 indices |
| GasMeasurement | all | 512 | mixed | logs gas consumed vs formula |

All vectors match `contracts_vecop_test.go`.

## Files

```
vecop-forge/
├── foundry.toml
├── run_forge_tests.sh
├── README.md
├── src/
│   └── VecOpTest.sol        # 6 tests + runAll()
└── test/
    └── VecOpForge.t.sol     # Forge wrapper + gas measurement
```
