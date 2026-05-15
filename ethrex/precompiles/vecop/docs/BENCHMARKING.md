# Benchmarking VECOP in Ethrex

How to recalibrate the gas table for the LEVM kernel.

## Two-level Bench Infrastructure in Ethrex

Ethrex offers two bench layers, mirroring what you'd expect from a
Rust project of this size:

| Layer | Where | What it measures |
|-------|-------|------------------|
| **Macro** (criterion) | `benches/` at repo root | `build_block` end-to-end (block construction including state, txs, etc.) |
| **Micro** (comparison harness) | `crates/vm/levm/bench/revm_comparison/` | Bytecode-level: runs a Solidity benchmark contract N×M times, prints wall time. Used to compare LEVM vs REVM. |

Neither targets precompiles natively, but `criterion` is the right tool
for our case — we want isolated ns/op measurements on the `vecop()`
function itself.

## Recommended Approach

The geth calibration workflow was:

1. `BenchmarkPrecompiledEcrecover` → ecrecover ns/op (the anchor)
2. `BenchmarkCalib_*` → VECOP ns/op for each (op, N)
3. `calibrate_gas.py` → `gas = ns_vecop × (3000 / ns_ecrecover)`

For ethrex, replicate via a `criterion` harness:

```toml
# crates/vm/levm/Cargo.toml
[dev-dependencies]
criterion = "0.5"

[[bench]]
name = "vecop_calibration"
harness = false
```

```rust
// crates/vm/levm/benches/vecop_calibration.rs
use bytes::Bytes;
use criterion::{black_box, criterion_group, criterion_main, Criterion};
use ethrex_common::types::Fork;
use ethrex_levm::precompiles::{ecrecover, /* path-export needed */};

fn bench_vecop(c: &mut Criterion) {
    // ... build VECOP calldata for (op, N) tuples
    // ... bench each via `ethrex_levm::vecop::vecop(&data, &mut gas, Fork::Osaka)`
}

fn bench_ecrecover(c: &mut Criterion) {
    // ... canonical ecrecover input vector
}

criterion_group!(benches, bench_ecrecover, bench_vecop);
criterion_main!(benches);
```

Then a small Python or Rust script reads `target/criterion/*/estimates.json`
(criterion writes structured output to disk) and emits an updated
`vecop_gas.rs`.

## Step-by-step

1. **Add the criterion harness above** (placeholder file in `crates/vm/levm/benches/`).
2. **Run**:
   ```bash
   cargo bench -p ethrex-levm --bench vecop_calibration -- --warm-up-time 1 --measurement-time 3
   ```
3. **Read** `target/criterion/vecop/<op>/<N>/new/estimates.json`. The
   `mean.point_estimate` is your ns/op for that cell.
4. **Compute** the calibration ratio from ecrecover.
5. **Regenerate** `src/vecop_gas.rs` with the new table.

## Cross-check with the Geth Numbers

After recalibrating, expect ethrex numbers to be **lower** than geth for
the same workload — LEVM avoids the CGO marshalling overhead that the
geth fork's AVX2 path pays on every call. The relative shape of the
table (ADD vs MUL, N=4 vs N=512) should match the geth ratios closely;
if it doesn't, that's a bug to investigate before publishing the new
table.

## Step 4 (later): End-to-end Falcon Bench

Once the precompile is calibrated, the end-to-end Falcon NTT bench is
trivial: deploy `FalconNTT_Packed.sol` from your existing NVMpy Foundry
project against the ethrex dev node, run `forge test --gas-report`,
and compare to the 16,513 / 16,523 gas figures from the geth fork.
