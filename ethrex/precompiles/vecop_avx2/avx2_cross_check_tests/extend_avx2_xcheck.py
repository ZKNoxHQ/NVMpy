#!/usr/bin/env python3
"""
Add an exhaustive cross-check test suite (Rust kernel vs AVX2 C kernel)
to crates/vm/levm/src/vecop.rs.

Adds bit-exact comparisons for the 6 ops the C kernel actually implements
(ADD, SUB, MUL, REPEAT, RESHAPE, STACK), across small / medium / large N
and both with and without modulus.

DOT, PERMUTE, WHERE are intentionally NOT cross-checked because the C
kernel doesn't implement them — they route to pure-Rust via the allowlist
dispatcher.

Idempotent: skips if the test function already exists.
"""

import sys
from pathlib import Path


CROSS_CHECK_BLOCK = '''
    // ---- Exhaustive Rust↔AVX2 cross-check ----

    #[cfg(feature = "vecop_avx2")]
    fn _xcheck(op: u8, n: usize, in_bit: u32, modulus: u32, label: &str) {
        if !std::is_x86_feature_detected!("avx2") { return; }
        // Build 2N input lanes: simple deterministic pattern depending on the
        // index — varies enough to catch indexing/permutation bugs but stays
        // below modulus when modulus > 0 so the comparison stays meaningful.
        let lanes: Vec<u32> = (0..(2 * n))
            .map(|i| {
                let v = ((i as u32).wrapping_mul(0x9E3779B1)) ^ 0x12345;
                if modulus > 0 { v % modulus } else { v }
            })
            .collect();
        let r1 = kernel_general(&lanes, n, in_bit, op, modulus);
        let r2 = crate::vecop_ffi::run_simple(&lanes, n, in_bit, op, modulus);
        assert_eq!(r1, r2, "Rust/AVX2 mismatch: {}", label);
    }

    macro_rules! xcheck {
        ($name:ident, $op:expr, $n:expr, $in_bit:expr, $mod:expr) => {
            #[cfg(feature = "vecop_avx2")]
            #[test]
            fn $name() {
                _xcheck($op, $n, $in_bit, $mod, stringify!($name));
            }
        };
    }

    // ADD: 3 sizes × {no-mod, mod=q12289}
    xcheck!(xc_add_n8_nomod,        OP_ADD,    8,  3, 0);
    xcheck!(xc_add_n8_falcon,       OP_ADD,    8,  3, 12289);
    xcheck!(xc_add_n64_falcon,      OP_ADD,    64, 6, 12289);
    xcheck!(xc_add_n512_falcon,     OP_ADD,    512, 9, 12289);

    // SUB: same sizes
    xcheck!(xc_sub_n8_falcon,       OP_SUB,    8,  3, 12289);
    xcheck!(xc_sub_n64_falcon,      OP_SUB,    64, 6, 12289);
    xcheck!(xc_sub_n512_falcon,     OP_SUB,    512, 9, 12289);

    // MUL: same sizes
    xcheck!(xc_mul_n8_falcon,       OP_MUL,    8,  3, 12289);
    xcheck!(xc_mul_n64_falcon,      OP_MUL,    64, 6, 12289);
    xcheck!(xc_mul_n512_falcon,     OP_MUL,    512, 9, 12289);
    xcheck!(xc_mul_n512_koalabear,  OP_MUL,    512, 9, 2130706433);  // KoalaBear

    // REPEAT: K = modulus field. Use small/medium N and K values that
    // exercise the table-lookup logic (K=1, K=N gives identity, K=N/2 mixes).
    xcheck!(xc_repeat_n8_k1,        OP_REPEAT, 8,  3, 1);
    xcheck!(xc_repeat_n64_k8,       OP_REPEAT, 64, 6, 8);
    xcheck!(xc_repeat_n512_k4,      OP_REPEAT, 512, 9, 4);

    // RESHAPE: K must divide N, K >= 2.
    xcheck!(xc_reshape_n8_k2,       OP_RESHAPE, 8,  3, 2);
    xcheck!(xc_reshape_n64_k8,      OP_RESHAPE, 64, 6, 8);
    xcheck!(xc_reshape_n512_k16,    OP_RESHAPE, 512, 9, 16);

    // STACK: modulus encodes (block << 16) | K. K must be >= 2; K*block
    // must divide N. Try multiple block sizes including the AVX2 fast paths.
    // block=1 (16-bit packed): mod = 0x00010002 → block=1, K=2
    xcheck!(xc_stack_n8_k2_b1,      OP_STACK,  8,  3, (1u32 << 16) | 2);
    xcheck!(xc_stack_n64_k2_b4,     OP_STACK,  64, 6, (4u32 << 16) | 2);
    xcheck!(xc_stack_n512_k2_b16,   OP_STACK,  512, 9, (16u32 << 16) | 2);
    // K=2, block=N/2 → identity (memcpy fast path)
    xcheck!(xc_stack_n512_k2_b256,  OP_STACK,  512, 9, (256u32 << 16) | 2);
'''


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: extend_avx2_xcheck.py <path/to/vecop.rs>")
    path = Path(sys.argv[1])
    text = path.read_text()

    if "fn _xcheck(" in text:
        print("[extend_avx2_xcheck] already extended, skipping")
        return

    # Insert at the end of the `mod tests { ... }` block. We anchor on the
    # final `}` of the file. The vecop.rs structure is:
    #   ... rest of code ...
    #   #[cfg(test)]
    #   mod tests {
    #       use super::*;
    #       fn ...
    #       ...
    #       <our cross-check tests insertion point>
    #   }   ← final brace of tests module = last `}` in the file
    text_rstripped = text.rstrip()
    if not text_rstripped.endswith("}"):
        raise SystemExit("[extend_avx2_xcheck] expected file to end with `}`")

    idx = text_rstripped.rfind("}")
    new_text = text_rstripped[:idx] + CROSS_CHECK_BLOCK + "}\n"

    path.write_text(new_text)
    print(f"[extend_avx2_xcheck] OK — inserted ~20 cross-check tests")


if __name__ == "__main__":
    main()
