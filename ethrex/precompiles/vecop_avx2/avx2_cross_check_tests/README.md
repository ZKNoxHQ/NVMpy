# A — Rust↔AVX2 Cross-Check Tests

Mini-package to extend the cross-check test in `vecop.rs`. Adds ~20 bit-exact
comparisons between the pure-Rust kernel and the AVX2 C kernel for the 6 ops
the C kernel actually implements:

| Op | Sizes tested | Moduli |
|------|--------------|--------|
| ADD | N=8, 64, 512 | 0 (wrap), 12289 (Falcon) |
| SUB | N=8, 64, 512 | 12289 |
| MUL | N=8, 64, 512 | 12289, 2130706433 (KoalaBear) |
| REPEAT | N=8, 64, 512 | K=1, 8, 4 |
| RESHAPE | N=8, 64, 512 | K=2, 8, 16 |
| STACK | N=8, 64, 512 | K=2 × block=1,4,16,256 |

DOT, PERMUTE, WHERE are **intentionally NOT cross-checked** because the C
kernel doesn't implement them (or implements them differently). They route
to pure-Rust via the allowlist dispatcher we set up in step 2.

## Apply

```bash
cd ~/Desktop/github/work_NVMpy
unzip ~/Downloads/avx2_cross_check_tests.zip
cd avx2_cross_check_tests
./extend_avx2_xcheck.sh
```

The script:
1. Patches `crates/vm/levm/src/vecop.rs` (inserts ~50 lines inside `mod tests`)
2. Builds with `--features vecop_avx2`
3. Runs the new tests (filter `xc_`)
4. Runs the full vecop suite to confirm nothing regressed

## Expected Result

```
xc_add_n8_nomod        ... ok
xc_add_n8_falcon       ... ok
xc_add_n64_falcon      ... ok
xc_add_n512_falcon     ... ok
xc_sub_n8_falcon       ... ok
xc_sub_n64_falcon      ... ok
xc_sub_n512_falcon     ... ok
xc_mul_n8_falcon       ... ok
xc_mul_n64_falcon      ... ok
xc_mul_n512_falcon     ... ok
xc_mul_n512_koalabear  ... ok
xc_repeat_n8_k1        ... ok
xc_repeat_n64_k8       ... ok
xc_repeat_n512_k4      ... ok
xc_reshape_n8_k2       ... ok
xc_reshape_n64_k8      ... ok
xc_reshape_n512_k16    ... ok
xc_stack_n8_k2_b1      ... ok
xc_stack_n64_k2_b4     ... ok
xc_stack_n512_k2_b16   ... ok
xc_stack_n512_k2_b256  ... ok
```

If any test fails, you've found a Rust/AVX2 divergence — either:
- a bug in the C kernel for that (op, N, modulus) combo
- a bug in the Rust port for that combo
- an out-of-scope C operation that slipped through the allowlist

The `assert_eq!` message points at the failing test name so you know which
combination diverges.

## Undo

```bash
./extend_avx2_xcheck.sh --undo
```
