//! AVX2 FFI bindings for the VECOP precompile.
//!
//! Bindings to `precompile_fast.c` — the same C source file used by the
//! geth fork. Compiled into a static lib by `build.rs` when the
//! `vecop_avx2` feature is enabled.
//!
//! Compile-time gating: the entire module is `#[cfg(feature = "vecop_avx2")]`.
//! Runtime gating: callers check `is_x86_feature_detected!("avx2")` and fall
//! back to the pure-Rust kernel if AVX2 is not available — important on CI
//! and ARM dev machines.

#![allow(unsafe_code, reason = "FFI to vetted, audited C kernel (precompile_fast.c)")]

// vecop_t in the C header: enum with values 0..8 corresponding to ADD..STACK.
// We pass our internal u8 op code through `as u32` since the Rust side
// already validates the op byte before calling into FFI.

unsafe extern "C" {
    /// SIMPLIFIED kernel: input is 2*N uint32, output is N uint32.
    /// Gathers A and B from input by `in_bit`, computes C, writes C[0..N-1].
    /// Used for ADD / SUB / MUL / DOT / PERMUTE / REPEAT / RESHAPE / STACK.
    fn vecop_simple(
        input: *const u32,
        output: *mut u32,
        n: usize,
        in_index_bit: u32,
        op: u32,
        modulus: u32,
    );

    /// WHERE kernel: input is 2*N uint32, output is 2*N uint32 (legacy 2N
    /// output for backwards compat in geth). For our use we only consume the
    /// first N. `mask` is 32 bytes (256 bits = enough for N ≤ 256).
    #[allow(dead_code, reason = "WHERE currently routes to the Rust kernel; \
                                 this binding is here for future symmetry.")]
    fn vecop_where(
        input: *const u32,
        output: *mut u32,
        n: usize,
        in_index_bit: u32,
        out_index_bit: u32,
        out_side: u32,
        mask: *const u8,
    );
}

/// Safe wrapper around `vecop_simple`. Allocates the output buffer of
/// length N and runs the C kernel.
///
/// # Safety contract (upheld here, not exposed to callers)
/// - `input` must contain at least `2 * n` u32 lanes.
/// - `op` must be a valid `vecop_t` value (0..=8). Caller validates this
///   via `decode_op` before reaching this function.
/// - `n` must be > 0.
///
/// All three conditions are guaranteed by the parser in `vecop.rs`.
pub fn run_simple(input: &[u32], n: usize, in_bit: u32, op: u8, modulus: u32) -> Vec<u32> {
    debug_assert!(input.len() >= 2 * n, "input must hold 2*N lanes");
    debug_assert!(op <= 8, "op must be a valid vecop_t");

    let mut out = vec![0u32; n];

    // SAFETY: input has at least 2*n lanes (debug_assert + parser invariant),
    // out is freshly allocated with n lanes, op is in [0,8], n > 0.
    // The C kernel reads exactly 2*n lanes and writes exactly n lanes.
    unsafe {
        vecop_simple(
            input.as_ptr(),
            out.as_mut_ptr(),
            n,
            in_bit,
            u32::from(op),
            modulus,
        );
    }
    out
}
