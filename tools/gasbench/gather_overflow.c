// Contrôle ASan de vecop_simple sur les formes qui débordaient avant v0.2.0
// (N non multiple de 2^(inBit+1)) : le noyau doit renvoyer un code < 0.
//
// gcc -O1 -g -mavx2 -fsanitize=address,undefined -I../../precompile \
//     -o /tmp/ovf gather_overflow.c ../../precompile/precompile_fast.c
// /tmp/ovf 600 8 ; /tmp/ovf 500 3 ; /tmp/ovf 1024 4
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include "precompile_fast.h"

int main(int argc, char** argv) {
    if (argc < 3) { fprintf(stderr, "usage: %s N inBit\n", argv[0]); return 1; }
    size_t N = strtoul(argv[1], 0, 10);
    uint32_t bit = (uint32_t)strtoul(argv[2], 0, 10);
    uint32_t* in = malloc(2 * N * 4 + 4);
    uint32_t* out = malloc(N * 4 + 4);
    for (size_t i = 0; i < 2 * N; i++) in[i] = (uint32_t)i;
    int rc = vecop_simple(in, out, N, bit, OP_ADD, 12289);
    printf("N=%zu inBit=%u rc=%d%s\n", N, bit, rc, rc ? " (rejeté)" : "");
    free(in);
    free(out);
    return 0;
}
