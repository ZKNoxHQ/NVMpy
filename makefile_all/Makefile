# =============================================================================
# NVMpy Makefile — VECOP precompile + opcode + SHAKE for Falcon-512 NTT
#
# Targets:
#   make test_ethfalcon   — full ETHFALCON verify bench vs pure-Yul baseline
#   make test_precompile  — build geth + precompile (0x20), run NTT tests
#   make test_opcode      — build geth + opcode (0x4c), compile Yul NTT, bench
#   make test_compare     — build both, compare gas side by side
#   make test_reshapentt  — test reshape NTT algebraic properties
#   make bench            — kernel calibration benchmarks (Go/C/AVX2 × all sizes)
#   make calibrate        — run benchmarks, generate vecop_gas_table.go
#   make gasview          — display current gas table
#   make shake            — build geth + SHAKE precompile (0x21), run tests
#   make clean            — remove build artifacts
#
# Variables:
#   GETH_DIR  — path to go-ethereum source (default: ~/go-ethereum)
# =============================================================================

GETH_DIR ?= $(HOME)/go-ethereum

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

.PHONY: all test_ethfalcon test_falcon test_falcon_nist test_precompile test_opcode test_compare test_reshapentt bench calibrate gasview shake shake_bench clean help

help:
	@echo ""
	@echo "  NVMpy — VECOP precompile + opcode + SHAKE for Falcon-512 NTT"
	@echo ""
	@echo "  make all               Full pipeline: clean → calibrate → all tests"
	@echo "  make test_ethfalcon    Full ETHFALCON verify bench vs pure-Yul baseline"
	@echo "  make test_falcon       Falcon NIST single-vector validation + bench"
	@echo "  make test_falcon_nist  Falcon NIST 100-vector KAT validation"
	@echo "  make test_precompile   Build geth with precompile (0x20), test NTT"
	@echo "  make test_opcode       Build geth with opcode (0x4c), compile Yul, bench"
	@echo "  make test_compare      Build both, compare gas side by side"
	@echo "  make test_reshapentt   Test reshape NTT algebraic properties + gas"
	@echo "  make bench             Kernel calibration (ecrecover anchor, all ops × N)"
	@echo "  make calibrate         Run benchmarks, generate calibrated vecop_gas_table.go"
	@echo "  make gasview           Display current gas costs per op × N"
	@echo "  make shake             Build geth with SHAKE precompile (0x21), test"
	@echo "  make clean             Remove build artifacts + clean geth core/vm"
	@echo ""
	@echo "  GETH_DIR=$(GETH_DIR)"
	@echo ""

# Full pipeline: clean state, recalibrate gas, run every test, end on KAT
# validation. Stops at the first failure. Designed to be re-runnable from
# any starting state (the clean step normalizes everything).
all:
	@echo ""
	@echo "════════════════════════════════════════════════════════════════"
	@echo "  NVMpy : full pipeline (clean → calibrate → all tests)"
	@echo "════════════════════════════════════════════════════════════════"
	@echo ""
	@echo "── [1/8] make clean ──"
	@$(MAKE) clean
	@echo ""
	@echo "── [2/8] reset geth core/vm to pristine state ──"
	@if [ -d "$(GETH_DIR)/.git" ]; then \
		echo "  Resetting tracked files in $(GETH_DIR)/core/vm/"; \
		cd $(GETH_DIR) && git checkout -- core/vm/ 2>/dev/null && git clean -fd core/vm/ 2>/dev/null; \
		echo "  Removing built geth binary"; \
		rm -f $(GETH_DIR)/build/bin/geth; \
		echo "  Done."; \
	else \
		echo "  WARNING: $(GETH_DIR) is not a git tree, skipping reset"; \
	fi
	@echo ""
	@echo "── [3/8] killing any running geth ──"
	@pkill -9 geth 2>/dev/null || true
	@sleep 2
	@echo ""
	@echo "── [4/8] make calibrate (regenerate gas table) ──"
	@$(MAKE) calibrate
	@echo ""
	@echo "── [5/8] make test_ethfalcon (installs precompile 0x20) ──"
	@pkill -9 geth 2>/dev/null || true
	@sleep 2
	@$(MAKE) test_ethfalcon
	@echo ""
	@echo "── [6/8] make test_falcon (installs SHAKE 0x21, single NIST vector) ──"
	@pkill -9 geth 2>/dev/null || true
	@sleep 2
	@$(MAKE) test_falcon
	@echo ""
	@echo "── [7/8] make test_falcon_nist (100 NIST KAT vectors) ──"
	@pkill -9 geth 2>/dev/null || true
	@sleep 2
	@$(MAKE) test_falcon_nist
	@echo ""
	@echo "── [8/8] cleanup ──"
	@pkill -9 geth 2>/dev/null || true
	@echo ""
	@echo "════════════════════════════════════════════════════════════════"
	@echo "  ✓ NVMpy : full pipeline completed successfully"
	@echo "════════════════════════════════════════════════════════════════"
	@echo ""

test_ethfalcon:
	@bash test_ethfalcon_nvmpy.sh $(GETH_DIR)

test_falcon:
	@bash test_falcon_nvmpy.sh $(GETH_DIR)

test_falcon_nist:
	@bash test_falcon_nist_kat.sh $(GETH_DIR) 100

test_precompile:
	@bash test_precompile.sh $(GETH_DIR)

test_opcode:
	@bash test_opcode.sh $(GETH_DIR)

test_compare:
	@bash test_compare.sh $(GETH_DIR)

test_reshapentt:
	@bash test_reshapentt.sh $(GETH_DIR)

bench:
	@bash benchmark.sh $(GETH_DIR)

calibrate:
	@bash calibrate.sh $(GETH_DIR)

gasview:
	@bash gasview.sh

shake:
	@bash SHAKE/test_shake.sh $(GETH_DIR)

shake_bench:
	@$(MAKE) -C SHAKE bench

clean:
	@echo "Cleaning build artifacts..."
	rm -rf solidity/out solidity/cache
	rm -rf SHAKE/solidity/out SHAKE/solidity/cache
	rm -f bench_results.txt
	rm -f solidity2/out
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
