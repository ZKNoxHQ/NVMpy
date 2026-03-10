#ifndef PRECOMPILE_FAST_H
#define PRECOMPILE_FAST_H

#include <stdint.h>
#include <stddef.h>

typedef enum { OP_ADD = 0, OP_SUB = 1, OP_MUL = 2, OP_DOT = 3, OP_PERMUTE = 4 } vecop_t;

void vecop_precompile_avx2(
    const uint32_t* in,
    uint32_t*       out,
    size_t          N,
    uint32_t        inIndexBit,
    uint32_t        outIndexBit,
    uint32_t        outSide,
    vecop_t         op,
    uint32_t        modulus);

#endif
