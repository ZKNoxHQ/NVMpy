# VECOP Precompile — Step 2: AVX2 Binding

This is **step 2** of the NVMpy → ethrex port. Step 1 (`ethrex_precompile/`)
installed the pure-Rust kernel; this step adds the AVX2 fast path.

## What This Does

- Compiles the **same `precompile_fast.c`** the geth fork uses into ethrex's
  LEVM as a static library (no duplicate C source — single source of truth)
- Adds FFI bindings (`vecop_ffi.rs`) gated behind the `vecop_avx2` Cargo feature
- Inserts a runtime dispatcher in `vecop.rs` that:
  - Uses AVX2 C kernel when the feature is on AND `is_x86_feature_detected!("avx2")` is true
  - Falls back to pure Rust otherwise (covers ARM CI, older Intel, zkVM guests)
- Adds a bit-exact cross-check test (Rust kernel vs C kernel) that runs
  whenever the feature is on

## Prerequisite

Step 1 must already be applied (`ethrex_precompile/` from the previous zip).

## Apply

```bash
# Default: ethrex at ~/Desktop/github/ethrex,
# C source at ../precompile relative to NVMpy root
cd ~/Desktop/github/work_NVMpy/ethrex_precompile_avx2
./create_vecop_fork_ethrex_avx2.sh
```

Override paths if needed:

```bash
ETHREX_DIR=/custom/ethrex \
GETH_PRECOMPILE_DIR=/custom/precompile \
  ./create_vecop_fork_ethrex_avx2.sh
```

Dry run / undo:

```bash
./create_vecop_fork_ethrex_avx2.sh ~/Desktop/github/ethrex --check
./create_vecop_fork_ethrex_avx2.sh ~/Desktop/github/ethrex --undo
```

## Build & Test

```bash
cd ~/Desktop/github/ethrex

# Default build (pure Rust)
cargo build --release

# AVX2 build (production)
cargo build --release --features vecop_avx2

# Cross-check test: Rust kernel vs C/AVX2 kernel
cargo test -p ethrex-levm avx2_matches_rust --features vecop_avx2

# All vecop tests with AVX2 on
cargo test -p ethrex-levm vecop --features vecop_avx2

# Dev node with AVX2 active
cargo run --release --features vecop_avx2 -- --dev --datadir memory
```

## What Gets Changed

| File | Change |
|------|--------|
| `crates/vm/levm/build.rs` | **new** — compiles `c/precompile_fast.c` under feature flag |
| `crates/vm/levm/src/vecop_ffi.rs` | **new** — `extern "C"` bindings + safe wrapper |
| `crates/vm/levm/c/precompile_fast.{c,h}` | **new** — copies of the geth-fork C source |
| `crates/vm/levm/Cargo.toml` | **patched** — adds `[build-dependencies] cc` + feature `vecop_avx2` |
| `crates/vm/levm/src/vecop.rs` | **patched** — inserts `mod vecop_ffi` + `run_general()` dispatcher + cross-check test |

All patches are idempotent.

## Dispatch Behavior

```
┌─────────────────────────────────────────────────────┐
│ Call to vecop() at address 0x20                     │
└─────────────────────┬───────────────────────────────┘
                      │
                      ▼
         ┌──────────────────────────┐
         │ parse_input (96B header) │
         └──────────────┬───────────┘
                        │
                        ▼
         ┌──────────────────────────┐
         │  op == WHERE ?           │──Yes──► kernel_where (Rust only)
         └──────────────┬───────────┘
                       No
                        │
                        ▼
         ┌──────────────────────────┐
         │ run_general()            │
         └──────────────┬───────────┘
                        │
            ┌───────────┴───────────┐
            ▼                       ▼
  ┌─────────────────────┐  ┌─────────────────────┐
  │ feature vecop_avx2  │  │ feature off         │
  │ AND CPU has AVX2 ?  │  │ OR no AVX2 CPU      │
  └─────────┬───────────┘  └─────────┬───────────┘
            │                        │
            ▼                        ▼
   vecop_ffi::run_simple      kernel_general
   (C / AVX2)                 (pure Rust)
```

## Performance Expectations

Based on the geth-fork numbers (Barrett AVX2 vs pure Go fallback):

| Op @ N=512 | Pure Rust (est.) | AVX2 | Speedup |
|------------|------------------|------|---------|
| ADD mod    | ~2 µs            | ~0.5 µs | ~4× |
| MUL mod    | ~6 µs            | ~1.5 µs | ~4× |
| Falcon NTT round-trip (N=512) | ~100 µs | ~25 µs | ~4× |

LEVM is in Rust, so the pure-Rust path should already be faster than the
geth pure-Go fallback. The AVX2 path keeps the same C kernel (no CGO
overhead this time — Rust FFI is essentially free), so AVX2 vs Rust
speedup should match or exceed the geth measurements.

## Cross-Validation

A unit test in `vecop.rs` (auto-inserted by the patch script) runs the
same input through both the pure-Rust kernel and the AVX2 kernel and
asserts bit-exact output:

```rust
#[cfg(feature = "vecop_avx2")]
#[test]
fn avx2_matches_rust_kernel_mul_n8() {
    let r1 = kernel_general(&lanes, n, in_bit, OP_MUL, modulus);
    let r2 = vecop_ffi::run_simple(&lanes, n, in_bit, OP_MUL, modulus);
    assert_eq!(r1, r2);
}
```

Extend this test with more (op, N, modulus) tuples as you trust the AVX2
path. The same pattern is what caught the gather/scatter bug in the geth
fork during early porting (see PROGRESS.md).

## C Source: Single Source of Truth

The script **copies** `precompile_fast.c` and `precompile_fast.h` from
`work_NVMpy/precompile/` into `crates/vm/levm/c/`. This means:

- **Edit once**, in `work_NVMpy/precompile/precompile_fast.c`
- **Re-run** `create_vecop_fork_ethrex_avx2.sh` to propagate
- Both forks (geth + ethrex) use bit-exact the same kernel

If you prefer a symlink instead of a copy, change one line in the script:
```bash
# Change this:
cp "$GETH_PRECOMPILE_DIR/precompile_fast.c" "$LEVM_C/precompile_fast.c"
# Into this:
ln -sf "$GETH_PRECOMPILE_DIR/precompile_fast.c" "$LEVM_C/precompile_fast.c"
```
Symlinks have the downside that you can't ship a self-contained `ethrex/`
clone, so the default is `cp`.

## WHERE Op: Stays Pure Rust

The WHERE op routes through the pure-Rust `kernel_where()` even when AVX2
is enabled. Reason: the C `vecop_where` uses the legacy 2N output layout
that requires extra adapter glue, and WHERE is not on the Falcon hot path
anyway. If you ever need WHERE acceleration, the wiring is straightforward —
the FFI binding is already declared (under `#[allow(dead_code)]` for now).

## Re-running the Smoke Test with AVX2

The `test_ethrex.sh` script from step 1 launches ethrex with the default
features. To smoke-test the AVX2 path through RPC, edit the cargo invocation:

```bash
# Change this line in test_ethrex.sh:
nohup cargo run --release -- --dev --datadir memory > "$LOG" 2>&1 &

# Into:
nohup cargo run --release --features vecop_avx2 -- --dev --datadir memory > "$LOG" 2>&1 &
```

The three assertions (ADD, MUL mod q=12289, SUB mod 7) should pass
identically — the dispatcher transparently routes them to the C kernel.

## Layout

```
ethrex_precompile_avx2/
├── README.md                              (this file)
├── create_vecop_fork_ethrex_avx2.sh       (main script)
├── build.rs                               (compiled into crates/vm/levm/)
├── src/
│   └── vecop_ffi.rs                       (FFI bindings + safe wrapper)
└── scripts/
    ├── patch_levm_cargo.py                (adds feature + build-dep)
    └── patch_vecop_rs.py                  (adds mod + dispatcher + test)
```

## Authors

ZKNOX — Renaud Dubois, Simon Masson
