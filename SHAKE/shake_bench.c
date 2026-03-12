/* shake_bench.c — Standalone benchmark: reference vs AVX2 Keccak
 *
 * Compile: gcc -mavx2 -O3 -march=native -o shake_bench \
 *          shake_bench.c shake_ref.c shake_avx2.c
 * Run:     ./shake_bench
 */

#include "shake_precompile.h"
#include <stdio.h>
#include <string.h>
#include <time.h>

static double bench_ns(void (*fn)(const uint8_t*, size_t, uint8_t*, size_t, int),
                       const uint8_t *in, size_t in_len,
                       uint8_t *out, size_t out_len,
                       int mode, int iters) {
    struct timespec t0, t1;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    for (int i = 0; i < iters; i++)
        fn(in, in_len, out, out_len, mode);
    clock_gettime(CLOCK_MONOTONIC, &t1);
    double ns = (t1.tv_sec - t0.tv_sec) * 1e9 + (t1.tv_nsec - t0.tv_nsec);
    return ns / iters;
}

int main(void) {
    uint8_t input[256];
    uint8_t out_ref[1024], out_avx[1024];

    memset(input, 0x42, sizeof(input));

    printf("SHAKE Benchmark: reference vs AVX2\n");
    printf("%-20s %12s %12s %8s\n", "Config", "Ref (ns)", "AVX2 (ns)", "Speedup");
    printf("%-20s %12s %12s %8s\n", "------", "--------", "---------", "-------");

    struct {
        const char *name;
        int mode;
        size_t in_len;
        size_t out_len;
    } cases[] = {
        {"128, in=0, out=32",     128,   0,   32},
        {"128, in=64, out=32",    128,  64,   32},
        {"128, in=256, out=32",   128, 256,   32},
        {"128, in=64, out=1024",  128,  64, 1024},
        {"256, in=0, out=32",     256,   0,   32},
        {"256, in=64, out=32",    256,  64,   32},
        {"256, in=256, out=32",   256, 256,   32},
        {"256, in=64, out=1024",  256,  64, 1024},
    };
    int ncases = sizeof(cases) / sizeof(cases[0]);

    for (int c = 0; c < ncases; c++) {
        size_t il = cases[c].in_len;
        size_t ol = cases[c].out_len;
        int mode = cases[c].mode;

        double ns_ref = bench_ns(shake_ref, input, il, out_ref, ol, mode, 10000);
        double ns_avx = bench_ns(shake_avx2, input, il, out_avx, ol, mode, 10000);

        /* Verify outputs match */
        if (memcmp(out_ref, out_avx, ol) != 0) {
            printf("%-20s  MISMATCH!\n", cases[c].name);
            continue;
        }

        printf("%-20s %12.0f %12.0f %7.2fx\n",
               cases[c].name, ns_ref, ns_avx, ns_ref / ns_avx);
    }

    return 0;
}
