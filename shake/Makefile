# SHAKE/Makefile — standalone C benchmarks for Keccak ref vs AVX2

CC = gcc
CFLAGS = -mavx2 -O3 -march=native -Wall -Wextra

.PHONY: bench clean

bench: shake_bench
	./shake_bench

shake_bench: shake_bench.c shake_ref.c shake_avx2.c shake_precompile.h
	$(CC) $(CFLAGS) -o $@ shake_bench.c shake_ref.c shake_avx2.c

clean:
	rm -f shake_bench
