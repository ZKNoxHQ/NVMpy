# VECOP Precompile — Ethrex Fork Guide

Rust port of the NVMpy VECOP precompile for [ethrex](https://github.com/lambdaclass/ethrex).
Equivalent of the `precompile/` directory for geth, but targeting ethrex's
LEVM (Rust EVM implementation).

## Status

**Step 1 — pure Rust, no AVX2.** This is the equivalent of the
`vecOpKernelGo` fallback path in the geth fork. The kernel is bit-exact
with the Go reference. AVX2 is step 2 (FFI binding to the existing
`precompile_fast.c` — same C source as the geth fork).

## Quick Start

```bash
# 1. Apply the fork (default paths: /home/reno/Desktop/github/ethrex)
./create_vecop_fork_ethrex.sh

# 2. Run tests
cd ~/Desktop/github/ethrex
cargo test -p ethrex-levm vecop                    # unit tests
cargo test -p ethrex-levm --test vecop_integration_test   # via dispatcher

# 3. Launch a dev node (VECOP active at 0x20 from Osaka, which is genesis)
make dev

# 4. From your Solidity / Yul contracts, staticcall 0x20 (same ABI as geth)
```

## What Gets Changed

### Files added to `crates/vm/levm/src/`

| File | Purpose |
|------|---------|
| `vecop.rs` | Parser (96-byte header + 2N lanes), pure-Rust kernel (port of `vecOpKernelGo`), entry function `vecop()` |
| `vecop_gas.rs` | Calibrated gas table (port of `vecop_gas_table.go`) |

### Files added to `crates/vm/levm/tests/`

| File | Purpose |
|------|---------|
| `vecop_integration_test.rs` | End-to-end tests via `execute_precompile` dispatcher |

### Files modified

| File | Change |
|------|--------|
| `crates/vm/levm/src/precompiles.rs` | 5 insertions, all idempotent |

The 5 insertions in `precompiles.rs`:

1. `mod vecop;` + `mod vecop_gas;` + `use vecop::vecop;`
2. `pub const VECOP: Precompile = ...` (after P256VERIFY)
3. Array length bump (`[Precompile; 19]` → `[Precompile; 20]`)
4. Push `VECOP` into the `PRECOMPILES` static list
5. Dispatch entry: `precompiles[VECOP.address.0[19] as usize] = Some(vecop as PrecompileFn);`

## Usage Modes

### Default (pure Rust)
```bash
./create_vecop_fork_ethrex.sh
```

### Custom ethrex path
```bash
./create_vecop_fork_ethrex.sh /custom/path/to/ethrex
# or via env:
ETHREX_DIR=/custom/path ./create_vecop_fork_ethrex.sh
```

### Dry run
```bash
./create_vecop_fork_ethrex.sh ~/Desktop/github/ethrex --check
```

### Undo
```bash
./create_vecop_fork_ethrex.sh ~/Desktop/github/ethrex --undo
```
Removes the new files and restores `precompiles.rs` from git (requires the
file to be under version control with the original state committed).

### AVX2 (step 2, not yet implemented)
```bash
./create_vecop_fork_ethrex.sh ~/Desktop/github/ethrex --avx2
# Currently exits with an explanation message.
```

## Address: 0x20

Same address as the geth fork — drop-in compatible with the existing
Solidity contracts (`ZKNOX_ethfalcon_NVMpy`, `ZKNOX_falcon_NVMpy`,
`FalconNTT_Packed`, etc.).

| Range | Precompile |
|-------|------------|
| 0x01–0x09 | Legacy (ecrecover, sha256, ..., blake2f) |
| 0x0a | KZG point evaluation (Cancun) |
| 0x0b–0x11 | BLS12-381 (Prague) |
| 0x12–0x1f | *free* |
| **0x20** | **VECOP** (added by NVMpy) |
| 0x100 | P256Verify (Osaka) |

## Input ABI

Same as the geth fork:

- **Header**: 96 bytes = `[opFlag(32) | mod/parameter(32) | inIndexBit(32)]`
- **Input**: 8×N bytes (2N lanes × 4 bytes BE)
- **Output**: 4×N bytes (N entries × 4 bytes BE)
- **N derivation**: `N = (input_length - 96) / 8`

Op flags (`header[31]`):

```
'+' ADD    '-' SUB    '*' MUL    '.' DOT
'P' PERMUTE  'W' WHERE  'R' REPEAT  'H' RESHAPE  'T' STACK
```

WHERE uses `header[32..64]` as a 32-byte mask (not as a modulus).

## Solidity Usage Example

```solidity
address constant VECOP = address(0x20);

function vecAdd(uint32[] memory a, uint32[] memory b)
    internal view returns (uint32[] memory)
{
    bytes memory payload = abi.encodePacked(
        bytes32("+"),         // op flag in last byte
        uint256(0),           // modulus (0 = no mod)
        uint256(0),           // inIndexBit
        _packLanes(a, b)      // 2N x uint32 big-endian
    );
    (bool ok, bytes memory out) = VECOP.staticcall(payload);
    require(ok, "vecop failed");
    return _unpackLanes(out);
}
```

## Architecture

```
crates/vm/levm/src/
├── precompiles.rs         (patched: registers VECOP at 0x20)
├── vecop.rs               (parse_input + kernel_general + kernel_where + vecop())
└── vecop_gas.rs           (vecop_lookup_gas — calibrated table)

crates/vm/levm/tests/
└── vecop_integration_test.rs   (end-to-end via execute_precompile)
```

### Entry point signature

Matches every other precompile in `precompiles.rs`:

```rust
pub fn vecop(
    calldata: &Bytes,
    gas_remaining: &mut u64,
    _fork: Fork,
) -> Result<Bytes, VMError>
```

## Repository Layout (Inside NVMPY)

After unzip:

```
NVMpy/
├── precompile/                       (existing — geth fork)
├── ethrex_precompile/                ← THIS PACKAGE
│   ├── README.md
│   ├── create_vecop_fork_ethrex.sh
│   ├── src/
│   │   ├── vecop.rs
│   │   └── vecop_gas.rs
│   ├── tests/
│   │   └── vecop_integration_test.rs
│   ├── scripts/
│   │   └── patch_precompiles.py
│   ├── c/
│   │   └── README.md                 (placeholder for AVX2 step)
│   └── docs/
│       └── BENCHMARKING.md
└── ...
```

## Step 2 Preview: AVX2 via FFI

The plan, for when step 1 is validated:

1. Add `[build-dependencies] cc = "1.0"` to `crates/vm/levm/Cargo.toml`
2. Add `[features] vecop_avx2 = []`
3. Add a `build.rs` that compiles `precompile_fast.c` with `-mavx2 -O3`
   when the feature is enabled (the C source is shared verbatim with the
   geth fork — same single source of truth)
4. Add `extern "C" { fn vecop_simple(...); }` in `vecop.rs` gated by
   `#[cfg(feature = "vecop_avx2")]`
5. Dispatch: if feature enabled and runtime detection passes
   (`std::is_x86_feature_detected!("avx2")`), call C; otherwise pure Rust

This keeps `precompile_fast.c` as the single source of truth for the
hot path. The Rust kernel stays as a guaranteed-correct fallback
(useful for zkVM guest programs that can't run AVX2 anyway).

## Step 3 Preview: Gas Calibration

The shipped table is calibrated against geth on an i7-1370P. To
recalibrate for ethrex (LEVM is in Rust, performance characteristics
will differ slightly), see `docs/BENCHMARKING.md`.

## Authors

ZKNOX — Renaud Dubois, Simon Masson
