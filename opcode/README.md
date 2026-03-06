# VECOP — Native EVM Opcode Integration for Geth

Integration scripts for adding `VECOP` (opcode `0x49`) as a first-class EVM
instruction in go-ethereum (Geth).

VECOP provides vectorised modular arithmetic over arrays of `uint32` elements,
with an AVX2 Barrett-reduction kernel as the backend. It is the runtime target
for the NTT precompile family (EIP-7885 / ZKNOX NVMpy track).

---

## Repository layout

```
vecop-geth/
├── README.md                 ← this file
├── integrate_vecop.sh        ← patches Geth sources, copies the C kernel
├── test_vecop.sh             ← generates & runs Go integration tests
├── precompile_fast.c         ← AVX2 Barrett-reduction kernel (C source)
└── precompile_fast.h         ← C header
```

---

## Prerequisites

| Tool | Version |
|------|---------|
| go-ethereum | ≥ v1.13 (Cancun or Prague branch) |
| Go | ≥ 1.21 |
| gcc / clang | AVX2 support (`-mavx2`), tested with gcc 12+ |
| Python 3 | ≥ 3.8 (used by the integration script for multi-line Go edits) |

`CGO_ENABLED=1` is required at build time.

---

## Quick start

```bash
# 1 — Clone or unpack this archive next to your go-ethereum checkout
unzip vecop-geth.zip          # or tar xf vecop-geth.tar.gz

# 2 — Integrate
./integrate_vecop.sh ~/go-ethereum

# 3 — Test
./test_vecop.sh ~/go-ethereum

# 4 — Build Geth
cd ~/go-ethereum
CGO_ENABLED=1 go build ./cmd/geth
```

---

## Opcode specification

### Identifier

| Field | Value |
|-------|-------|
| Opcode | `0x49` |
| Mnemonic | `VECOP` |
| EIP | EIP-XXXX (ZKNOX NVMpy track) |

### Stack ABI

VECOP pops **8** items and pushes **1**.

```
Stack (top → bottom)            Type     Description
─────────────────────────────────────────────────────────────
[0]  inOffset                   uint64   memory offset of input
[1]  inLen                      uint64   byte length of input (= 8·N)
[2]  outOffset                  uint64   memory offset of output
[3]  inIndexBit                 uint32   gather  index bit
[4]  outIndexBit                uint32   scatter index bit
[5]  outSide                    uint32   scatter side (0 or 1)
[6]  op                         uint8    operation code (see below)
[7]  modulus                    uint32   Barrett modulus; 0 = no reduction
─────────────────────────────────────────────────────────────
→    status                     uint64   0 = success, 1 = error
```

### Operation codes

| Value | Name | Description |
|-------|------|-------------|
| 0 | `ADD` | Element-wise addition |
| 1 | `SUB` | Element-wise subtraction |
| 2 | `MUL` | Element-wise multiplication |
| 3 | `DOT` | Dot product (result in `out[0]`, rest zeroed) |

### Memory layout

Input memory contains two concatenated arrays of `N` × `uint32` (little-endian):

```
[  A[0] A[1] … A[N-1]  |  B[0] B[1] … B[N-1]  ]
 ←────── 4·N bytes ────→ ←────── 4·N bytes ────→
```

**N must be a power of two.**  `inLen = 8·N`.

Output is written to `[outOffset, outOffset + 4·N)`.

### Gas model

```
gas = 8 + N
```

where `N = inLen / 8` is the number of element pairs.

---

## What the integration script does

`integrate_vecop.sh` performs the following steps automatically:

1. **Copies the AVX2 kernel** (`precompile_fast.c/.h`) into `core/vm/`.
2. **Registers the opcode constant** `VECOP = 0x49` in `core/vm/opcodes.go`.
3. **Adds gas constants** `VecopBaseGas` and `VecopPerElem` to
   `params/protocol_params.go`.
4. **Creates `core/vm/instructions_vecop.go`** — the Go/CGo handler
   (`opVecop`, `gasVecop`, `memoryVecop`).
5. **Wires the operation** into the instruction set table in
   `core/vm/jump_table.go` (targets `newPragueInstructionSet` if present,
   falls back to `newCancunInstructionSet`).
6. Reminds you to build with `CGO_ENABLED=1`.
7. **Runs a smoke-test** `go build ./core/vm/` to catch obvious breakage.

The script is idempotent: re-running it on an already-patched tree skips
steps where the marker strings are already present.

---

## What the test script does

`test_vecop.sh` writes a self-contained Go test file into `core/vm/`,
executes it, then removes it (unless `KEEP_TESTS=1`).

| Test | What is verified |
|------|-----------------|
| `TestVecopADD` | Element-wise addition, N ∈ {1,4,8,64,256}, with and without modulus |
| `TestVecopSUB` | Subtraction mod p, result always in [0, p) |
| `TestVecopMUL` | Multiplication mod p, cross-checked against scalar reference |
| `TestVecopDOT` | Dot product mod p, result in `out[0]` |
| `TestVecopNoMod` | ADD / MUL with `modulus = 0` (wrapping arithmetic) |
| `TestVecopIdentityFastPath` | Zero-allocation fast-path (`inBit = outBit = log2(N)`) |
| `TestVecopGasCost` | Gas consumed equals exactly `8 + N` |
| `TestVecopBitShuffle` | All `(inBit, outBit)` pairs execute without panic |

The gas test isolates VECOP cost precisely: it runs the same bytecode twice
(once with VECOP, once with the opcode byte patched to `JUMPDEST`) and
subtracts the overhead.

---

## Manual build & test

```bash
cd ~/go-ethereum

# Build
CGO_ENABLED=1 go build ./cmd/geth

# Run only VECOP tests
CGO_ENABLED=1 go test ./core/vm/ -run TestVecop -v -timeout 120s

# Full vm package test suite
CGO_ENABLED=1 go test ./core/vm/ -timeout 300s
```

---

## Troubleshooting

**`cgo: C compiler not found`**  
Install `gcc` or `clang` with AVX2 support:
```bash
sudo apt install gcc   # Debian/Ubuntu
brew install gcc       # macOS
```

**`VECOP already present — skipping`**  
The script detected the marker string from a previous run. Safe to ignore.

**`Could not find 'return instructionSet' in newPragueInstructionSet`**  
Your Geth fork uses a different instruction-set constructor name.  
Edit the `TARGET_FN` variable near the top of `integrate_vecop.sh`.

**Build error: `unknown field memorySize`**  
Older Geth versions (< v1.12) use a slightly different `operation` struct.  
Replace `memorySize: memoryVecop` with `memorySize: memoryVecop,` and
check the struct definition in `core/vm/jump_table.go`.

---

## Relation to EIP-7885 and NVMpy

```
EIP-8051  Dilithium precompile  ─┐
EIP-8052  Falcon precompile     ─┤  algorithm-specific
                                 │
EIP-7885  NTT precompile        ←┤  "precompile in the middle"
          (NTT_FW, NTT_INV,      │   4 addresses 0x12–0x15
           VECMULMOD, VECADDMOD) │
                                 │
VECOP opcode (this work)        ←┘  generic, zero call overhead
NVMpy / VECOP track                  led by ZKNOX
```

VECOP replaces the `CALL`-based dispatch of the precompile approach with a
single opcode instruction, eliminating the input/output copy overhead that
made the precompile approach memory-cost-prohibitive for NTT inner loops.

---

## Authors

ZKNOX — Simon Masson, Renaud, Yoon Hyoung Lee  
Contact: [zknox.io](https://zknox.io)
