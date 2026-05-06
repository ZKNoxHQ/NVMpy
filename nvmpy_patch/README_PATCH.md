# NVMpy patch — coexistence + ecrecover bench

This patch fixes the issues that prevent `make all` from running the full
pipeline cleanly. Applied as a one-shot script that modifies your existing
NVMpy checkout.

## What it does

1. **Removes** `precompile/gas_table.go` (legacy duplicate that conflicted
   with `vecop_gas_table.go` — both define `VecopLookupGas`).

2. **Patches** `precompile/contracts_vecop_ckernel.go` to include
   `vecop_avx2.h` instead of the legacy `precompile_fast.h`. This makes
   the file work whether installed by `test_precompile`, `test_opcode`, or
   `test_compare` (all three converge on `vecop_avx2.h`).

3. **Adds** `precompile/ecrecover_bench_test.go` defining
   `BenchmarkRefEcrecover` — the benchmark reference that `benchmark.sh`
   was looking for at the gas calibration step.

4. **Patches** `test_precompile.sh` to:
   - Copy the C kernel as `vecop_avx2.{c,h}` instead of
     `precompile_fast.{c,h}` (consistent with the other scripts).
   - Remove a stray `rm -f vecop_avx2.{c,h}` that came right after the
     install and was nuking the kernel files.

5. **Installs** a new `Makefile` with:
   - `make all` running the 12 test stages from clean state to NIST KAT.
   - `_ensure_gas_table` internal target that auto-generates the gas
     table and installs the ecrecover bench in the geth tree before
     any test.

## Installation

```bash
cd ~/Desktop/github/work_NVMpy
unzip -o ~/Downloads/nvmpy_patch.zip
bash nvmpy_patch/apply_patches.sh
```

The script reports each step. After it completes, the repo is ready
for the full pipeline.

## Running

```bash
# Full reset
make clean
cd ~/go-ethereum && git checkout -- core/vm/ && git clean -fd core/vm/ && cd -
pkill -9 geth ; sleep 2

# Full pipeline (12 stages, ~12-15 min)
make all 2>&1 | tee /tmp/all.log
```

Expected final output:

```
════════════════════════════════════════════════════════════════
  ✓ NVMpy : full pipeline completed successfully
════════════════════════════════════════════════════════════════
```

## Files in this patch

```
nvmpy_patch/
├── README_PATCH.md                       (this file)
├── apply_patches.sh                      one-shot applier (chmod +x)
├── Makefile                              new Makefile with `make all`
└── precompile/
    ├── contracts_vecop_ckernel.go        patched: includes vecop_avx2.h
    └── ecrecover_bench_test.go           new: BenchmarkRefEcrecover
```
