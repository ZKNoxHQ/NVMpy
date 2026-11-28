#ifndef PRECOMPILE_FAST_H
#define PRECOMPILE_FAST_H

#include <stdint.h>
#include <stddef.h>

typedef enum {
    OP_ADD     = 0,
    OP_SUB     = 1,
    OP_MUL     = 2,
    OP_DOT     = 3,
    OP_PERMUTE = 4,
    OP_WHERE   = 5,
    OP_REPEAT  = 6,
    OP_RESHAPE = 7,
    OP_STACK   = 8
} vecop_t;

/* Largest supported N (lanes per operand), see contracts_vecop.go. */
#define VECOP_MAX_LOG_N 16
#define VECOP_MAX_N     ((size_t)1 << VECOP_MAX_LOG_N)

/* Return codes of vecop_simple. */
#define VECOP_OK          0
#define VECOP_ERR_SHAPE  -1   /* N == 0, N > VECOP_MAX_N or N not a power of two */
#define VECOP_ERR_INBIT  -2   /* inIndexBit > log2(N) */
#define VECOP_ERR_OP     -3   /* unknown op, or WHERE (handled in Go) */
#define VECOP_ERR_ALLOC  -4

/*
 * Input 2N lanes, output N lanes.
 *
 * Gather: lane i goes to A when ((i >> inIndexBit) & 1) == 0, to B otherwise.
 * With N a power of two and inIndexBit <= log2(N) this splits the input into
 * blocks of 2^inIndexBit lanes, alternately A and B; inIndexBit = log2(N)
 * gives A = in[0..N), B = in[N..2N).
 *
 * Arithmetic (modulus m != 0) is exact for every 32-bit input, reduced or not:
 *   ADD  C[j] = (A[j] + B[j]) mod m
 *   SUB  C[j] = (A[j] - B[j]) mod m        (integer difference, result in [0, m))
 *   MUL  C[j] = (A[j] * B[j]) mod m
 *   DOT  C[0] = (sum_j A[j] * B[j]) mod m, C[1..N) = 0
 * With m == 0 the same operations wrap modulo 2^32.
 *
 * Bit-exact with vecOpKernelGo (contracts_vecop.go) on every valid input.
 */
int vecop_simple(
    const uint32_t* in,
    uint32_t*       out,
    size_t          N,
    uint32_t        inIndexBit,
    vecop_t         op,
    uint32_t        modulus);

/*
 * Single pass on big-endian buffers: lanes = 2N BE uint32 (8N bytes),
 * out = 4N bytes, every byte written; mask = 32 bytes for WHERE, else NULL.
 * Same validity rules and results as vecop_simple; out must not overlap lanes.
 */
int vecop_run_be(
    const uint8_t*  lanes,
    uint8_t*        out,
    size_t          N,
    uint32_t        inIndexBit,
    vecop_t         op,
    uint32_t        modulus,
    const uint8_t*  mask);

#endif
