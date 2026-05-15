# =============================================================================
# NVMpy Makefile — VECOP precompile + opcode + SHAKE for Falcon-512 & Dilithium NTT
#
# Targets:
#   make test_ethfalcon       — full ETHFALCON verify bench vs pure-Yul baseline
#   make test_falcon_ntt      — build geth + precompile (0x20), run Falcon NTT tests
#   make test_dilithium_ntt   — build geth + precompile (0x20), run Dilithium NTT tests
#   make test_opcode          — build geth + opcode (0x4c), compile Yul NTT, bench
#   make test_compare         — build both, compare gas side by side
#   make test_reshapentt      — test reshape NTT algebraic properties
#   make bench                — kernel calibration benchmarks (Go/C/AVX2 × all sizes)
#   make calibrate            — run benchmarks, generate vecop_gas_table.go
#   make gasview              — display current gas table
#   make shake                — build geth + SHAKE precompile (0x21), run tests
#   make test_falcon_ethrex   — Falcon-NIST verify end-to-end on ethrex (Rust client)
#   make clean                — remove build artifacts
#
# Variables:
#   GETH_DIR    — path to go-ethereum source (default: ~/go-ethereum)
#   ETHREX_DIR  — path to lambdaclass/ethrex source (default: ~/Desktop/github/ethrex)
# =============================================================================

GETH_DIR ?= $(HOME)/go-ethereum
ETHREX_DIR ?= $(HOME)/Desktop/github/ethrex

# ── Auto-detect AVX2 at build time ──────────────────────────────────────────
HAS_AVX2 := $(shell grep -qm1 ' avx2 ' /proc/cpuinfo 2>/dev/null && echo 1 || echo 0)
ifeq ($(HAS_AVX2),1)
  VECOP_GO_TAGS := urfave_cli_no_docs,ckzg,vecop_avx2
  $(info [NVMpy] AVX2 detected → using C/AVX2 kernel)
else
  VECOP_GO_TAGS := urfave_cli_no_docs,ckzg
  $(info [NVMpy] AVX2 not detected → using pure Go kernel)
endif
export VECOP_GO_TAGS

.PHONY: all _ensure_gas_table test_ethfalcon test_falcon test_falcon_nist test_falcon_ntt test_dilithium_ntt test_dilithium_nist bench_dilithium_nist bench_dilithium_baseline test_opcode test_compare test_reshapentt bench calibrate gasview shake shake_bench test_falcon_ethrex clean help

help:
	@echo ""
	@echo "  NVMpy — VECOP precompile + opcode + SHAKE for Falcon-512 & Dilithium NTT"
	@echo ""
	@echo "  make all                   Full pipeline: clean → calibrate → all tests (geth + ethrex)"
	@echo "  make test_ethfalcon        Full ETHFALCON verify bench vs pure-Yul baseline"
	@echo "  make test_falcon           Falcon NIST single-vector validation + bench"
	@echo "  make test_falcon_nist      Falcon NIST 100-vector KAT validation"
	@echo "  make test_falcon_ntt       Build geth with precompile (0x20), test Falcon NTT"
	@echo "  make test_dilithium_ntt    Build geth with precompile (0x20), test Dilithium NTT"
	@echo "  make test_dilithium_nist   Dilithium NIST FIPS 204 KAT verification"
	@echo "  make bench_dilithium_nist     Dilithium NIST (NVMpy) component-level gas benchmarks"
	@echo "  make bench_dilithium_baseline Pure-Yul Dilithium baseline component benchmarks"
	@echo "  make test_opcode           Build geth with opcode (0x4c), compile Yul, bench"
	@echo "  make test_compare          Build both, compare gas side by side"
	@echo "  make test_reshapentt       Test reshape NTT algebraic properties + gas"
	@echo "  make bench                 Kernel calibration (ecrecover anchor, all ops × N)"
	@echo "  make calibrate             Run benchmarks, generate calibrated vecop_gas_table.go"
	@echo "  make gasview               Display current gas costs per op × N"
	@echo "  make shake                 Build geth with SHAKE precompile (0x21), test"
	@echo "  make test_falcon_ethrex    Falcon-NIST verify end-to-end on ethrex (Rust client)"
	@echo "  make clean                 Remove build artifacts + clean geth core/vm"
	@echo ""
	@echo "  GETH_DIR=$(GETH_DIR)"
	@echo "  ETHREX_DIR=$(ETHREX_DIR)"
	@echo ""

# Full pipeline: clean state, recalibrate gas, run every test, end on KAT
# validation. Stops at the first failure. Designed to be re-runnable from
# any starting state (the clean step normalizes everything).
#
# Note: `make all` runs each test in a separate sub-make so that any geth
# patches made by a test (precompile, opcode, etc.) only persist while the
# next test is compatible with them. Tests are ordered from low-level to
# high-level so each can build on the geth state of the previous one.
# Step 15 runs the ethrex Falcon KAT — independent of geth state, but
# requires the ethrex precompiles already installed (see ethrex/README.md).
all:
	@echo ""
	@echo "════════════════════════════════════════════════════════════════"
	@echo "  NVMpy : full pipeline (clean → calibrate → all tests)"
	@echo "════════════════════════════════════════════════════════════════"
	@echo ""
	@echo "── [1/15] make clean (geth core/vm + forge artifacts) ──"
	@$(MAKE) clean
	@echo ""
	@echo "── [2/15] reset geth core/vm to pristine state ──"
	@if [ -d "$(GETH_DIR)/.git" ]; then \
		echo "  Resetting tracked files in $(GETH_DIR)/core/vm/"; \
		cd $(GETH_DIR) && git checkout -- core/vm/ 2>/dev/null && git clean -fd core/vm/ 2>/dev/null; \
		echo "  Removing built geth binary"; \
		rm -f $(GETH_DIR)/build/bin/geth; \
		echo "  Done."; \
	else \
		echo "  WARNING: $(GETH_DIR) is not a git tree, skipping reset"; \
	fi
	@pkill -9 geth 2>/dev/null || true
	@sleep 2
	@echo ""
	@echo "── [3/15] make bench (raw kernel benchmarks: Go vs C/AVX2 vs ecrecover) ──"
	@$(MAKE) bench
	@echo ""
	@echo "── [4/15] make calibrate (regenerate vecop_gas_table.go from benchmarks) ──"
	@$(MAKE) calibrate
	@echo ""
	@echo "── [5/15] make gasview (display calibrated gas table) ──"
	@$(MAKE) gasview
	@echo ""
	@echo "── [6/15] make test_opcode (low-level NTT via opcode 0x4c) ──"
	@pkill -9 geth 2>/dev/null || true
	@sleep 2
	@$(MAKE) test_opcode
	@echo ""
	@echo "── [7/15] make test_compare (precompile vs opcode cross-check) ──"
	@pkill -9 geth 2>/dev/null || true
	@sleep 2
	@$(MAKE) test_compare
	@echo ""
	@echo "── [8/15] make shake (SHAKE-256 precompile 0x21 standalone tests) ──"
	@pkill -9 geth 2>/dev/null || true
	@sleep 2
	@$(MAKE) shake
	@echo ""
	@echo "── [9/15] make test_falcon_ntt (low-level Falcon NTT via precompile 0x20) ──"
	@pkill -9 geth 2>/dev/null || true
	@sleep 2
	@$(MAKE) test_falcon_ntt
	@echo ""
	@echo "── [10/15] make test_dilithium_ntt (low-level Dilithium NTT via precompile 0x20) ──"
	@pkill -9 geth 2>/dev/null || true
	@sleep 2
	@$(MAKE) test_dilithium_ntt
	@echo ""
	@echo "── [11/15] make test_ethfalcon (full ETHFALCON verifier, 5 KAT vectors) ──"
	@pkill -9 geth 2>/dev/null || true
	@sleep 2
	@$(MAKE) test_ethfalcon
	@echo ""
	@echo "── [12/15] make test_falcon (Falcon NIST single-vector validation) ──"
	@pkill -9 geth 2>/dev/null || true
	@sleep 2
	@$(MAKE) test_falcon
	@echo ""
	@echo "── [13/15] make test_falcon_nist (100 NIST KAT vectors) ──"
	@pkill -9 geth 2>/dev/null || true
	@sleep 2
	@$(MAKE) test_falcon_nist
	@echo ""
	@echo "── [14/15] make test_dilithium_nist (Dilithium NIST FIPS 204 KAT, NVMpy) ──"
	@pkill -9 geth 2>/dev/null || true
	@sleep 2
	@$(MAKE) test_dilithium_nist
	@echo ""
	@echo "── [15/15] make test_falcon_ethrex (Falcon-NIST verify on ethrex / Rust client) ──"
	@pkill -9 geth 2>/dev/null || true
	@pkill -9 -f "target/release/ethrex" 2>/dev/null || true
	@pkill -9 -f "cargo run" 2>/dev/null || true
	@sleep 2
	@$(MAKE) test_falcon_ethrex
	@echo ""
	@echo "── cleanup ──"
	@pkill -9 geth 2>/dev/null || true
	@pkill -9 -f "target/release/ethrex" 2>/dev/null || true
	@echo ""
	@echo "════════════════════════════════════════════════════════════════"
	@echo "  ✓ NVMpy : full pipeline completed successfully"
	@echo "════════════════════════════════════════════════════════════════"
	@echo ""
	@echo "════════════════════════════════════════════════════════════════"
	@echo ""

# Internal target: ensures precompile/vecop_gas_table.go and the ecrecover
# reference benchmark exist, and copies them into the geth tree. All test
# targets depend on this so any of them can run in isolation.
_ensure_gas_table:
	@if [ ! -f precompile/vecop_gas_table.go ]; then \
		echo "  precompile/vecop_gas_table.go missing, generating default..."; \
		bash scripts/gen_default_gas.sh; \
	fi
	@mkdir -p $(GETH_DIR)/core/vm 2>/dev/null || true
	@cp precompile/vecop_gas_table.go $(GETH_DIR)/core/vm/ 2>/dev/null || true
	@if [ -f precompile/tests/ecrecover_bench_test.go ]; then \
		cp precompile/tests/ecrecover_bench_test.go $(GETH_DIR)/core/vm/ 2>/dev/null || true; \
	elif [ -f precompile/ecrecover_bench_test.go ]; then \
		cp precompile/ecrecover_bench_test.go $(GETH_DIR)/core/vm/ 2>/dev/null || true; \
	fi

test_ethfalcon: _ensure_gas_table
	@bash scripts/test_ethfalcon_nvmpy.sh $(GETH_DIR)

test_falcon: _ensure_gas_table
	@bash scripts/test_falcon_nvmpy.sh $(GETH_DIR)

test_falcon_nist: _ensure_gas_table
	@bash scripts/test_falcon_nist_kat.sh $(GETH_DIR) 100

test_falcon_ntt: _ensure_gas_table
	@bash scripts/test_falcon_ntt.sh $(GETH_DIR)

test_dilithium_ntt: _ensure_gas_table
	@bash scripts/test_dilithium_ntt.sh $(GETH_DIR)

test_dilithium_nist: _ensure_gas_table
	@bash scripts/test_dilithium_nist.sh $(GETH_DIR)

bench_dilithium_nist: _ensure_gas_table
	@bash scripts/bench_dilithium_nist.sh $(GETH_DIR)

bench_dilithium_baseline: _ensure_gas_table
	@bash scripts/bench_dilithium_baseline.sh $(GETH_DIR)


test_opcode: _ensure_gas_table
	@bash scripts/test_opcode.sh $(GETH_DIR)

test_compare: _ensure_gas_table
	@bash scripts/test_compare.sh $(GETH_DIR)

test_reshapentt: _ensure_gas_table
	@bash scripts/test_reshapentt.sh $(GETH_DIR)

bench: _ensure_gas_table
	@bash scripts/benchmark.sh $(GETH_DIR)

calibrate: _ensure_gas_table
	@bash scripts/calibrate.sh $(GETH_DIR)

gasview:
	@bash scripts/gasview.sh

shake:
	@bash shake/test_shake.sh $(GETH_DIR)

shake_bench:
	@$(MAKE) -C shake bench

# ── Ethrex (Rust EVM client) ─────────────────────────────────────────────────
# Falcon-NIST signature verification end-to-end on ethrex via the ported
# precompiles (VECOP 0x20, SHAKE-256 0x21). Independent of geth state.
#
# Requires:
#   - ethrex source tree at ETHREX_DIR (branch eip-8141-devnet)
#   - precompiles already installed (run the create_*.sh scripts in
#     ethrex/precompiles/{vecop,vecop_avx2,shake}/ if not already done)
#   - forge, cast (Foundry)
#
# Two phases: (1) verifyKAT through the on-chain decompressor — fast smoke,
# (2) verify(...) direct apple-to-apple bench against the geth numbers.
test_falcon_ethrex:
	@echo ""
	@echo "── Phase 1: full KAT runner (verifyKAT through wrapper) ──"
	@ETHREX_DIR=$(ETHREX_DIR) bash ethrex/tests/falcon_kat/run_falcon_kat_on_ethrex.sh
	@echo ""
	@echo "── Phase 2: apple-to-apple bench (verify direct) ──"
	@ETHREX_DIR=$(ETHREX_DIR) bash ethrex/tests/falcon_kat/bench_verify_direct.sh

clean:
	@echo "Cleaning build artifacts..."
	rm -rf solidity/out solidity/cache
	rm -rf shake/solidity/out shake/solidity/cache
	rm -rf ethrex/tests/falcon_ntt/foundry/out ethrex/tests/falcon_ntt/foundry/cache
	rm -rf ethrex/tests/falcon_kat/foundry/out ethrex/tests/falcon_kat/foundry/cache
	rm -f bench_results.txt
	@if [ -f "$(GETH_DIR)/core/vm/contracts_vecop.go" ]; then \
		echo "  Removing VECOP/SHAKE files from $(GETH_DIR)/core/vm/"; \
		rm -f $(GETH_DIR)/core/vm/contracts_vecop.go; \
		rm -f $(GETH_DIR)/core/vm/contracts_vecop_run.go; \
		rm -f $(GETH_DIR)/core/vm/contracts_vecop_test.go; \
		rm -f $(GETH_DIR)/core/vm/contracts_vecop_bench_test.go; \
		rm -f $(GETH_DIR)/core/vm/contracts_vecop_cbench_test.go; \
		rm -f $(GETH_DIR)/core/vm/contracts_vecop_ckernel.go; \
		rm -f $(GETH_DIR)/core/vm/contracts_vecop_run_avx2.go; \
		rm -f $(GETH_DIR)/core/vm/contracts_vecop_cgo.go; \
		rm -f $(GETH_DIR)/core/vm/contracts_vecop_ntt_test.go; \
		rm -f $(GETH_DIR)/core/vm/instructions_vecop.go; \
		rm -f $(GETH_DIR)/core/vm/vecop_gas_table.go; \
		rm -f $(GETH_DIR)/core/vm/vecop_avx2.c; \
		rm -f $(GETH_DIR)/core/vm/vecop_avx2.h; \
		rm -f $(GETH_DIR)/core/vm/precompile_fast.c; \
		rm -f $(GETH_DIR)/core/vm/precompile_fast.h; \
		rm -f $(GETH_DIR)/core/vm/precompile_vecop.h; \
		rm -f $(GETH_DIR)/core/vm/precompile_vecop.c.inc; \
		rm -f $(GETH_DIR)/core/vm/contracts_shake.go; \
		rm -f $(GETH_DIR)/core/vm/contracts_shake_test.go; \
	fi
	@echo "Done."
