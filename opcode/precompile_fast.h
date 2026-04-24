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

void vecop_precompile_avx2(
    const uint32_t* in,
    uint32_t*       out,
    size_t          N,
    uint32_t        inIndexBit,
    uint32_t        outIndexBit,
    uint32_t        outSide,
    vecop_t         op,
    uint32_t        modulus);

/*
 * WHERE: C[j] = mask_bit_j ? B[j] : A[j]
 * mask is 32 bytes. Bit (7 - j%8) of byte (j/8) selects B when 1, A when 0.
 * Same gather/scatter semantics as other ops.
 */
void vecop_where(
    const uint32_t* in,
    uint32_t*       out,
    size_t          N,
    uint32_t        inIndexBit,
    uint32_t        outIndexBit,
    uint32_t        outSide,
    const uint8_t*  mask);

/*
 * SIMPLIFIED: input 2N, output N. No scatter, no copy.
 * Gathers by inBit, computes C, writes C[0..N-1] to out.
 */
void vecop_simple(
    const uint32_t* in,
    uint32_t*       out,
    size_t          N,
    uint32_t        inIndexBit,
    vecop_t         op,
    uint32_t        modulus);

#endif
