# SHAKE-256 Precompile — Ethrex Fork

Rust port of the NVMpy SHAKE-256 precompile (address `0x21`).
Sibling of `ethrex_precompile/` (VECOP at `0x20`).

## Why

Falcon-NIST verification (`ZKNOX_falcon_NVMpy.verify`) calls
`staticcall(0x21, ...)` from `_hashToPointNIST_inline` to compute the
SHAKE-256 XOF used in `hashToPoint`. Without this precompile registered,
Falcon-NIST signature verification reverts on the first hash.

## What's Simpler vs VECOP

- **No FFI**, no C code, no feature flag, no AVX2 dispatch.
  The workspace's `sha3 = "0.10.8"` crate (already an ethrex-levm
  dependency) provides Keccak-f[1600] with asm-optimized inner loops on
  x86_64 via the `keccak` backend. Performance should be within a
  small factor of geth's `golang.org/x/crypto/sha3`.
- **Single source file** (`shake_precompile.rs`, ~200 lines including 11 tests).
- **No allowlist gymnastics** — only one ABI shape, only mode 256 accepted.

If after measurement the Rust path is too slow vs the geth fork, we can
add an AVX2 binding to `shake_avx2.c` later, using the exact same pattern
as VECOP step 2. But likely unnecessary.

## ABI (identical to geth)

```
Input:  [0..31]   mode    uint256 (256 = SHAKE-256, only supported mode)
        [32..63]  outLen  uint256 (1..=65536)
        [64..]    data    raw input bytes
Output: outLen bytes of SHAKE-256 XOF
```

Gas: `60 + (ceil(input_bytes/32) + ceil(outLen/32)) * 12`

## Apply

```bash
cd ~/Desktop/github/work_NVMpy
unzip ~/Downloads/shake_ethrex.zip      # extracts to scripts/shake_ethrex/
cd scripts/shake_ethrex
./create_shake_precompile_ethrex.sh --check   # dry-run
./create_shake_precompile_ethrex.sh           # apply
```

Modes:
- `./create_shake_precompile_ethrex.sh /path/to/ethrex` — custom ETHREX_DIR
- `./create_shake_precompile_ethrex.sh --undo`          — restore from git
- `NO_BUILD=1 ./create_shake_precompile_ethrex.sh`      — skip cargo check

## What Gets Changed

| File | Change |
|------|--------|
| `crates/vm/levm/src/shake_precompile.rs` | **new** — precompile entry + 11 tests |
| `crates/vm/levm/src/lib.rs` | **patched** — adds `pub mod shake_precompile;` |
| `crates/vm/levm/src/precompiles.rs` | **patched** — 5 idempotent insertions |

The five insertions in `precompiles.rs`:

1. `use crate::shake_precompile::shake;` (after VECOP's use line if present)
2. `pub const SHAKE_PRECOMPILE: Precompile = ...` (after VECOP const if present, else after P256VERIFY)
3. `[Precompile; N]` → `[Precompile; N+1]`
4. Push `SHAKE_PRECOMPILE,` into the `PRECOMPILES` array
5. Dispatch entry: `precompiles[SHAKE_PRECOMPILE.address.0[19] as usize] = Some(shake as PrecompileFn);`

## Tests

```bash
cd ~/Desktop/github/ethrex
cargo test -p ethrex-levm shake256
```

Should show **11 passing**, including:

- `shake256_empty_32` — NIST FIPS 202 reference vector for `SHAKE-256("")`
- `shake256_abc_32` — NIST vector for `SHAKE-256("abc")`
- `shake256_nist_448bit` — NIST 448-bit message vector
- `shake256_nist_896bit` — NIST 896-bit message vector
- `shake256_xof_prefix_consistency` — `SHAKE-256(x, 32) == SHAKE-256(x, 1024)[..32]`
  (essential property for Falcon-NIST `hashToPoint`)
- `shake256_empty_64_extended` — 64-byte extension of empty digest
- `gas_accounting_64_in_32_out` — `64+32 input → 60+(2+1)*12 = 96 gas`
- `rejects_mode_128`, `rejects_zero_out_len`, `rejects_oversized_out_len`, `rejects_short_input`

## Integration with Falcon

Once installed:

1. **Precompile registered at 0x21** ✓
2. **Solidity contracts in `falcon_nist/`** already call `staticcall(0x21, ...)` — no Solidity changes
3. **End-to-end test**: deploy `ZKNOX_falcon_NVMpy_KATWrapper` and call `verifyKAT(pk, sm, mlen)`
   with NIST KAT vectors from `falcon512-KAT.rsp`

See `scripts/ethrex/run_falcon_kat_on_ethrex.sh` (next package) for the
end-to-end runner.

## Why "Step 1" Only — No AVX2 Variant

The shake_avx2.c benchmarks in the geth fork report 1.5-2× over the
scalar reference. But:

1. ethrex's `sha3` crate uses the `keccak` backend, which already has
   significant scalar optimization (loop unrolling, register allocation).
   The actual delta vs the geth `x/crypto/sha3` is probably 1.5× or less.

2. The Falcon hash-to-point path is only ~4 Keccak-f permutations per
   `verify` (40-byte input, 2048-byte output → ceil(2048/136)+1 ≈ 16
   permutations on the squeeze side). Even a 2× speedup saves at most
   tens of microseconds per signature.

3. If the bench shows we need it, the binding template from VECOP step 2
   maps directly: `build.rs` compiles `shake_avx2.c`, runtime dispatch
   via `is_x86_feature_detected!("avx2")`, etc.

Measure first, optimize second.
