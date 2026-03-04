# VECOP Precompile — Forge Test Suite

Solidity tests for the VECOP precompile (`0x20`) deployed and tested on a patched geth fork.

**Why not `forge test --fork-url`?**  Forge uses its own EVM (revm) which doesn't
know about custom precompiles. We deploy the test contract on the actual geth node
and call test functions via `cast call`, so geth's EVM (with the precompile) executes them.

## Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation) (`forge`, `cast`)
- Go 1.22+ (to build geth)
- Patched geth with VECOP precompile — run `./run_all.sh ~/go-ethereum` from `gethfork/` first

## Quick start

```bash
./run_forge_tests.sh ~/go-ethereum
```

Builds geth, starts `--dev` node, compiles, deploys `VecOpTest`, runs all tests via
`cast call`, measures gas, stops geth.

## Manual

```bash
# Terminal 1: start patched geth
cd ~/go-ethereum && go build ./cmd/geth
./build/bin/geth --dev --http --http.api eth,net,web3,personal

# Terminal 2: deploy & test
cd vecop-forge/
forge build
CONTRACT=$(forge create src/VecOpTest.sol:VecOpTest \
    --rpc-url http://127.0.0.1:8545 \
    --from $(cast rpc eth_accounts --rpc-url http://127.0.0.1:8545 | jq -r '.[0]') \
    --unlocked | grep -oP 'Deployed to: \K0x\w+')

cast call $CONTRACT "runAll()(string)" --rpc-url http://127.0.0.1:8545
# => "ALL PASSED"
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

All vectors match `contracts_vecop_test.go`.

## Files

```
vecop-forge/
├── foundry.toml
├── run_forge_tests.sh      # build geth + deploy + cast call
├── README.md
└── src/
    └── VecOpTest.sol        # 6 tests + runAll()
```
