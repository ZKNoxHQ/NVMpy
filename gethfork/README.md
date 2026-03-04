# VECOP Precompile -- Geth Fork Guide

## Quick Start

```bash
# 1. Clone this repo (or copy files) next to your geth checkout
git clone <this-repo> vecop_fork
cd vecop_fork

# 2. Run the fork script (pure Go, no CGO needed)
./create_vecop_fork.sh ~/go-ethereum

# 3. Done. Build geth:
cd ~/go-ethereum && make geth
```

## What Gets Changed

### Files added to `core/vm/`

| File | Build tag | Purpose |
|------|-----------|---------|
| `contracts_vecop.go` | *(none)* | Struct, `Name()`, `RequiredGas()`, input parser, helpers |
| `contracts_vecop_run.go` | `!vecop_avx2` | Pure Go `Run()` method (default) |
| `contracts_vecop_cgo.go` | `vecop_avx2` | CGO/AVX2 `Run()` method (opt-in) |
| `precompile_vecop.h` | — | C header (AVX2 mode only) |
| `precompile_vecop.c.inc` | — | C kernel (AVX2 mode only) |

### Files modified

| File | Change |
|------|--------|
| `contracts.go` | 1 line added to `PrecompiledContractsOsaka` map |

That's it. One line patched, rest are new files.

## Build Modes

### Pure Go (default)
```bash
./create_vecop_fork.sh ~/go-ethereum
cd ~/go-ethereum && go build ./cmd/geth
```

### AVX2 (optimized, x86-64 only)
```bash
./create_vecop_fork.sh ~/go-ethereum --avx2
cd ~/go-ethereum && CGO_ENABLED=1 go build -tags vecop_avx2 ./cmd/geth
```

### Undo everything
```bash
./create_vecop_fork.sh ~/go-ethereum --undo
```

### Dry run (inspect, no changes)
```bash
./create_vecop_fork.sh ~/go-ethereum --check
```

## Gas Calibration

The default gas constants are placeholders. To calibrate:

```bash
# 1. Benchmark ecrecover on your machine
cd ~/go-ethereum
go test -bench BenchmarkPrecompiledEcrecover/ -benchtime=2s -count=3 ./core/vm/
# Note the ns/op, e.g. 54484

# 2. Benchmark VECOP
cd vecop_bench/
CGO_ENABLED=1 go test -bench BenchmarkCalib_ -benchtime=2s -count=3 -timeout=30m .

# 3. Calibrate
python3 calibrate_gas.py vecop_calib.txt --ecrecover-ns 54484

# 4. Update constants in contracts_vecop.go
#    Replace baseGas and perLaneGas with calibrated values
```

## Address: 0x20

| Range | Precompile |
|-------|------------|
| 0x01–0x09 | Legacy (ecrecover, sha256, ..., blake2f) |
| 0x0a | KZG point evaluation (Cancun) |
| 0x0b–0x11 | BLS12-381 (Prague) |
| 0x12–0x1f | *free* |
| **0x20** | **VECOP** |
| 0x100 | P256Verify (Osaka) |

## Solidity Usage

```solidity
address constant VECOP = address(0x20);

function vecAdd(uint32[] memory a, uint32[] memory b)
    internal view returns (uint32[] memory)
{
    // Pack: op="+" | mod=0 | inBit=0 | outBit=0 | outSide=0 | lanes...
    bytes memory payload = abi.encodePacked(
        bytes32("+"),           // op
        uint256(0),             // modulus (0 = no mod)
        uint256(0),             // inIndexBit
        uint256(0),             // outIndexBit
        uint256(0),             // outSide
        _packLanes(a, b)       // 2N x uint32 big-endian
    );
    (bool ok, bytes memory out) = VECOP.staticcall(payload);
    require(ok, "vecop failed");
    return _unpackLanes(out);
}
```

## Architecture

```
contracts_vecop.go          contracts_vecop_run.go     contracts_vecop_cgo.go
(always compiled)           (tag: !vecop_avx2)         (tag: vecop_avx2)
┌─────────────────┐        ┌──────────────────┐       ┌──────────────────┐
│ vecOpPrecompile  │        │ Run() {          │       │ Run() {          │
│   Name()         │        │   parse input    │       │   parse input    │
│   RequiredGas()  │        │   vecOpKernelGo  │       │   C.vecop_avx2   │
│ vecOpParseInput  │        │   encode output  │       │   encode output  │
│ vecOpDecodeBE    │        │ }                │       │ }                │
│ vecOpEncodeBE    │        │                  │       │                  │
│ vecOpDecodeOp    │        │ vecOpKernelGo()  │       │  (calls C code)  │
└─────────────────┘        └──────────────────┘       └──────────────────┘
```

## File Layout

```
vecop_fork/
├── create_vecop_fork.sh       # Main fork script
├── contracts_vecop.go         # → core/vm/ (common)
├── contracts_vecop_run.go     # → core/vm/ (pure Go Run)
├── contracts_vecop_cgo.go     # → core/vm/ (CGO Run)
├── precompile_vecop.h         # → core/vm/ (C header)
├── precompile_fast.c          # → core/vm/precompile_vecop.c.inc
├── README.md                  # This file
└── calibration/
    ├── calibrate_gas.py       # Gas calibration script
    ├── calibration_bench_test.go
    └── setup_and_calibrate.sh
```
