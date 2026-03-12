# =============================================================================
# NVMpy Makefile — VECOP precompile + opcode for Falcon-512 NTT
#
# Targets:
#   make test_precompile  — build geth + precompile (0x20), run NTT tests
#   make test_opcode      — build geth + opcode (0x4c), compile Yul NTT, bench
#   make test_compare     — build both, compare gas side by side
#   make bench            — kernel calibration benchmarks (Go/C/AVX2 × all sizes)
#   make clean            — remove build artifacts
#
# Variables:
#   GETH_DIR  — path to go-ethereum source (default: ~/go-ethereum)
# =============================================================================

GETH_DIR ?= $(HOME)/go-ethereum

.PHONY: test_precompile test_opcode test_compare bench clean help

help:
	@echo ""
	@echo "  NVMpy — VECOP precompile + opcode for Falcon-512 NTT"
	@echo ""
	@echo "  make test_precompile   Build geth with precompile (0x20), test NTT"
	@echo "  make test_opcode       Build geth with opcode (0x4c), compile Yul, bench"
	@echo "  make test_compare      Build both, compare gas side by side"
	@echo "  make bench             Kernel calibration (ecrecover anchor, all ops × N)"
	@echo "  make clean             Remove build artifacts"
	@echo ""
	@echo "  GETH_DIR=$(GETH_DIR)"
	@echo ""

test_precompile:
	@bash test_precompile.sh $(GETH_DIR)

test_opcode:
	@bash test_opcode.sh $(GETH_DIR)

test_compare:
	@bash test_compare.sh $(GETH_DIR)

bench:
	@bash benchmark.sh $(GETH_DIR)

clean:
	@echo "Cleaning build artifacts..."
	rm -rf solidity/out solidity/cache
	rm -f bench_results.txt
	rm -f solidity2/out
	@# Clean geth artifacts (optional, only if GETH_DIR exists)
	@if [ -f "$(GETH_DIR)/core/vm/contracts_vecop.go" ]; then \
		echo "  Removing VECOP files from $(GETH_DIR)/core/vm/"; \
		rm -f $(GETH_DIR)/core/vm/contracts_vecop.go; \
		rm -f $(GETH_DIR)/core/vm/contracts_vecop_run.go; \
		rm -f $(GETH_DIR)/core/vm/contracts_vecop_test.go; \
		rm -f $(GETH_DIR)/core/vm/contracts_vecop_bench_test.go; \
		rm -f $(GETH_DIR)/core/vm/contracts_vecop_cbench_test.go; \
		rm -f $(GETH_DIR)/core/vm/contracts_vecop_ckernel.go; \
		rm -f $(GETH_DIR)/core/vm/instructions_vecop.go; \
		rm -f $(GETH_DIR)/core/vm/vecop_avx2.c; \
		rm -f $(GETH_DIR)/core/vm/vecop_avx2.h; \
		rm -f $(GETH_DIR)/core/vm/precompile_fast.c; \
		rm -f $(GETH_DIR)/core/vm/precompile_fast.h; \
	fi
	@echo "Done."
