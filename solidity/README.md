# VECOP — Forge Test Suite

Solidity tests for VECOP, a vectorised `uint32` operation with optional Barrett modular reduction, targeting Ethereum as either a **precompile** (`0x20`, current prototype) or a **native EVM opcode** (`0x4c`, active development track).

**Why not `forge test --fork-url`?**  Forge uses its own EVM (revm) which doesn't
know about custom opcodes or precompiles. We deploy the test contract on the actual geth node
and call test functions via `cast call`/`cast send`, so geth's EVM (with the custom opcode) executes them.

---

## Two tracks

### Track A — Precompile `0x20` (prototype)

The original implementation. Solidity contracts invoke VECOP via `staticcall` to address `0x20`, passing a 160-byte header followed by packed `uint32` data.

**Limitation:** every call copies the full data array into calldata and again into returndata. For a Falcon-512 NTT (~27 calls × 2048 bytes each direction) this amounts to ~110 KB of copies per NTT — a significant overhead that defeats part of the purpose of hardware acceleration.

### Track B — Native opcode `0x4c` (current)

VECOP is registered as opcode `0x4c` directly in the EVM jump table. The opcode pops **8 stack arguments** (memory pointers + parameters) and operates **in-place on EVM memory** — no data is ever copied.

```
Stack (top → bottom):
  inOffset | inLen | outOffset | inBit | outBit | outSide | op | modulus
```

This is the fundamental advantage over a precompile: the AVX2 kernel receives raw EVM memory pointers and writes results back to the same region. A full Falcon-512 NTT passes only 8 integers per VECOP call regardless of N.

**Gas model:** `8 + N` (N = number of uint32 element pairs).

---

## Solidity integration — the stub technique

`verbatim_Ni_Mo` (the Yul primitive for embedding arbitrary opcodes) is only available in pure `.yul` files, not in Solidity inline assembly. To invoke opcode `0x4c` from Solidity without patching the compiler, we deploy a **33-byte stub contract** at construction time:

```
Runtime bytecode (33 bytes):
  PUSH1 224 CALLDATALOAD   ← modulus  (bottom of stack)
  PUSH1 192 CALLDATALOAD   ← op
  PUSH1 160 CALLDATALOAD   ← outSide
  PUSH1 128 CALLDATALOAD   ← outBit
  PUSH1  96 CALLDATALOAD   ← inBit
  PUSH1  64 CALLDATALOAD   ← outOffset
  PUSH1  32 CALLDATALOAD   ← inLen
  PUSH1   0 CALLDATALOAD   ← inOffset (top of stack)
  0x4c                     ← VECOP
  PUSH1 0 MSTORE  PUSH1 32 PUSH1 0 RETURN
```

The main contract calls it via `delegatecall`, which executes the stub — including the `0x4c` opcode — inside the **caller's memory context**. VECOP sees and modifies the caller's memory directly; only 256 bytes of scalar arguments transit through calldata.

The shared base contract `VecOpBase` provides `_pack`/`_unpack` helpers (bswap32, little-endian layout for the x86 AVX2 kernel) and `_vecop()` which builds the 256-byte calldata and fires the delegatecall.

---

## Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation) (`forge`, `cast`)
- Go 1.22+ and CGO-capable toolchain (to build geth with AVX2 kernel)
- Python 3 (for deterministic contract address computation in the test harness)
- Patched geth with VECOP opcode — run `./integrate_vecop.sh ~/go-ethereum` from `opcode/` first

## Quick start

```bash
# 1. Build patched geth (from opcode/)
./integrate_vecop.sh ~/go-ethereum
cd ~/go-ethereum && CGO_ENABLED=1 make geth

# 2. Run full test suite (from solidity/)
./run_solidity_tests.sh ~/go-ethereum/build/bin/geth
```

Starts a `--dev` node, compiles all contracts with `--via-ir`, deploys via direct JSON-RPC, runs all 11 tests, measures NTT gas.

## Manual

```bash
# Terminal 1: start patched geth
~/go-ethereum/build/bin/geth --dev --dev.gaslimit 0xffffffffffffffff \
    --http --http.api eth,net,web3,personal

# Terminal 2: deploy & test
cd solidity/
forge build --via-ir
# deploy VecOpTest_Opcode, FalconNTT_Tests — see run_solidity_tests.sh for deploy pattern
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
| NTT roundtrip | FWD+INV | 512 | 12289 | poly = iNTT(NTT(poly)) |
| Linearity | FWD | 512 | 12289 | NTT(a+b) = NTT(a)+NTT(b) |
| Range | FWD+INV | 512 | 12289 | all outputs < Q |
| Identity mul | FWD+INV | 512 | 12289 | poly × 1 = poly |
| Convolution | FWD+INV | 512 | 12289 | [1,2,3]×[4,5]=[4,13,22,15,0,…] |

All scalar vectors match `contracts_vecop_test.go`. NTT vectors are verified against a reference Python implementation.

## Files

```
opcode/
├── integrate_vecop.sh      # patches go-ethereum with opcode 0x4c
├── test_vecop.sh            # low-level opcode tests (Go/EVM direct)
├── precompile_fast.c        # AVX2 Barrett kernel
├── precompile_fast.h
└── claude.md                # full technical synthesis

solidity/
├── foundry.toml
├── run_solidity_tests.sh    # start geth + deploy + cast send + gas report
└── src/
    ├── VecOpBase.sol        # stub deployment + pack/unpack/vecop helpers
    ├── VecOpTest_Opcode.sol # scalar VECOP tests (inherits VecOpBase)
    ├── FalconNTT_Opcode.sol # Falcon-512 NTT core (inherits VecOpBase)
    └── FalconNTT_Tests.sol  # NTT tests + gas measurement (inherits FalconNTT_Opcode)
```
