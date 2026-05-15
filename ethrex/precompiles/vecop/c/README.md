# C Sources — AVX2 Binding (Step 2)

This directory is a **placeholder** for step 2 of the porting plan.

## Plan

When the pure-Rust version is validated end-to-end, step 2 will:

1. Symlink (or copy) `precompile_fast.c` and `precompile_fast.h` from
   the sibling `../precompile/` directory — the **same C source** that
   the geth fork compiles. Single source of truth across geth + ethrex.

2. Add a `build.rs` to `crates/vm/levm/` that compiles this C with
   `-mavx2 -O3` when the `vecop_avx2` Cargo feature is enabled:

   ```rust
   // build.rs
   fn main() {
       #[cfg(feature = "vecop_avx2")]
       cc::Build::new()
           .file("../../ethrex_precompile/c/precompile_fast.c")
           .flag("-mavx2")
           .flag("-O3")
           .compile("vecop_avx2");
   }
   ```

3. Add an `extern "C"` block in `vecop.rs`:

   ```rust
   #[cfg(feature = "vecop_avx2")]
   extern "C" {
       fn vecop_simple(
           input: *const u32, output: *mut u32, n: usize,
           in_bit: u32, op: u32, modulus: u32,
       );
   }
   ```

4. Runtime dispatch: when the feature is enabled AND
   `std::is_x86_feature_detected!("avx2")` returns true, route to C;
   otherwise fall back to the pure-Rust kernel.

## Why Not Do It Now

- Pure Rust validates the registration, parsing, gas accounting, and the
  whole ethrex integration plumbing — none of which depend on which
  kernel actually runs.
- A regression in the AVX2 path is much easier to spot when the Rust
  kernel is already known-good and bit-exact-tested.
- Some environments (zkVM guest programs, ARM CI runners) genuinely
  can't use AVX2 — the Rust path is the fallback they need anyway.

## Sharing C Source with Geth

The `create_vecop_fork_ethrex.sh --avx2` flow (step 2 implementation)
will not copy `precompile_fast.c` — it will reference it from the
sibling geth precompile dir, so any C kernel change made for one fork
is automatically picked up by the other. Single source of truth, no
divergence risk.
