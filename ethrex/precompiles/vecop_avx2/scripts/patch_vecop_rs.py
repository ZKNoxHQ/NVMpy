#!/usr/bin/env python3
"""
Patch vecop.rs (step 1) to add AVX2 FFI dispatch (step 2).

Three insertions:
  1. New module declaration: `#[cfg(feature = "vecop_avx2")] mod vecop_ffi;`
  2. Update doc comment: "step 2 lands in a feature flag" → describe current state.
  3. In `vecop()`, wrap the kernel calls in a feature-gated runtime dispatch:
       - if vecop_avx2 + cpu has avx2 → call vecop_ffi::run_simple
       - else → existing Rust kernels

Idempotent.
"""

import re
import sys
from pathlib import Path


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: patch_vecop_rs_for_avx2.py <path/to/vecop.rs>")
    path = Path(sys.argv[1])
    text = path.read_text()

    if "mod vecop_ffi;" in text:
        print("[patch_vecop] already patched, skipping")
        return

    # ---- 1. Add `mod vecop_ffi;` after `use crate::vecop_gas::...;` ----
    use_anchor = "use crate::vecop_gas::vecop_lookup_gas;\n"
    if use_anchor not in text:
        raise SystemExit("[patch_vecop] expected use line not found — wrong vecop.rs version?")
    insertion = (
        use_anchor
        + "\n"
        + "#[cfg(feature = \"vecop_avx2\")]\n"
        + "mod vecop_ffi;\n"
    )
    text = text.replace(use_anchor, insertion, 1)

    # ---- 2. Wrap the general-kernel call in feature-gated dispatch ----
    # Original block in step 1 ends with:
    #   let out = if parsed.op == OP_WHERE {
    #       ...
    #       kernel_where(&parsed.lanes, parsed.n, parsed.in_bit, m)
    #   } else {
    #       kernel_general(&parsed.lanes, parsed.n, parsed.in_bit, parsed.op, parsed.modulus)
    #   };
    #
    # We replace ONLY the else branch with feature-gated dispatch. WHERE
    # stays in pure Rust (the C kernel uses a different output layout and we
    # don't want to deal with that complexity here — WHERE is rare anyway).

    old_else = (
        "    } else {\n"
        "        kernel_general(&parsed.lanes, parsed.n, parsed.in_bit, "
        "parsed.op, parsed.modulus)\n"
        "    };\n"
    )
    new_else = (
        "    } else {\n"
        "        run_general(&parsed.lanes, parsed.n, parsed.in_bit, "
        "parsed.op, parsed.modulus)\n"
        "    };\n"
    )
    if old_else not in text:
        raise SystemExit("[patch_vecop] could not find the kernel_general else-branch — \
patcher expects exact step-1 vecop.rs")
    text = text.replace(old_else, new_else, 1)

    # ---- 3. Insert the run_general dispatcher before the test module ----
    # Anchor: the `#[cfg(test)]` line that opens the test module.
    dispatcher = """
// ---------- Kernel dispatcher (AVX2 vs pure Rust) ----------

/// Dispatcher for the "general" kernel (everything except WHERE).
///
/// When the `vecop_avx2` feature is enabled AND the CPU advertises AVX2 at
/// runtime, the C/AVX2 kernel from `precompile_fast.c` is used. Otherwise we
/// fall back to the pure-Rust kernel (`kernel_general`).
///
/// The runtime check matters: a binary built with `--features vecop_avx2`
/// could still end up running on a CPU without AVX2 (older hardware, CI,
/// emulation), and the AVX2 path would SIGILL there. The pure-Rust fallback
/// keeps the precompile working in that case.
#[inline]
fn run_general(input: &[u32], n: usize, in_bit: u32, op: u8, modulus: u32) -> Vec<u32> {
    #[cfg(feature = "vecop_avx2")]
    {
        if std::is_x86_feature_detected!("avx2") {
            return vecop_ffi::run_simple(input, n, in_bit, op, modulus);
        }
    }
    kernel_general(input, n, in_bit, op, modulus)
}

"""

    test_anchor = "#[cfg(test)]\nmod tests {\n"
    if test_anchor not in text:
        raise SystemExit("[patch_vecop] could not find #[cfg(test)] anchor")
    text = text.replace(test_anchor, dispatcher + test_anchor, 1)

    # ---- 4. Add an AVX2/pure-Rust cross-check test ----
    # Append a small test block after the existing tests that runs the same
    # input through both kernels (when the feature is on) and asserts they
    # match bit-exact.
    cross_check_test = """
    #[cfg(feature = "vecop_avx2")]
    #[test]
    fn avx2_matches_rust_kernel_mul_n8() {
        if !std::is_x86_feature_detected!("avx2") {
            // Test is a no-op on non-AVX2 hardware.
            return;
        }
        let n = 8;
        let in_bit = 3;
        let modulus = 12289u32;
        // 2N = 16 lanes
        let lanes: Vec<u32> = (1u32..=16).collect();
        let r1 = kernel_general(&lanes, n, in_bit, OP_MUL, modulus);
        let r2 = vecop_ffi::run_simple(&lanes, n, in_bit, OP_MUL, modulus);
        assert_eq!(r1, r2, "AVX2 and Rust kernels must produce bit-exact outputs");
    }
"""

    # Insert just before the closing `}` of the tests module. The tests module
    # ends with `\n}\n` at end-of-file; we insert before the final `}`.
    if text.rstrip().endswith("}"):
        # Replace the final `}` (closing the `mod tests`) with our test + `}`
        idx = text.rstrip().rfind("}")
        text = text[:idx] + cross_check_test + "}\n"

    path.write_text(text)
    print("[patch_vecop] OK — vecop.rs upgraded to step-2 AVX2 dispatch")


if __name__ == "__main__":
    main()
