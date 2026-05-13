/*
 * nvmpy_ntt_test.c — NVMpy precompile: 6 ops + Falcon-512 NTT test
 * Compile: gcc -mavx2 -O3 -o nvmpy_test nvmpy_ntt_test.c -lm
 *
 * Ops: ADD, SUB, MUL, REPEAT, RESHAPE, STACK
 * All take 2N uint32 input, return N uint32 output.
 */
#include <immintrin.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define FALCON_Q   12289
#define FALCON_N   512
#define FALCON_PSI 10302
#define FALCON_INV 8974
#define FALCON_NINV 12265

enum { OP_ADD=0, OP_SUB=1, OP_MUL=2, OP_REPEAT=3, OP_RESHAPE=4, OP_STACK=5 };

/* ════════════════════════════════════════════════════════════════════
 * Helpers
 * ════════════════════════════════════════════════════════════════════ */
static uint64_t modpow(uint64_t base, uint64_t exp, uint64_t mod) {
    uint64_t r = 1; base %= mod;
    while (exp > 0) {
        if (exp & 1) r = r * base % mod;
        base = base * base % mod;
        exp >>= 1;
    }
    return r;
}

static uint32_t bit_reverse(uint32_t x, int bits) {
    uint32_t r = 0;
    for (int i = 0; i < bits; i++) { r = (r << 1) | (x & 1); x >>= 1; }
    return r;
}

/* ════════════════════════════════════════════════════════════════════
 * Gather: split in[2N] into A[N] and B[N] by inBit
 * ════════════════════════════════════════════════════════════════════ */
static void gather(const uint32_t* in, uint32_t* A, uint32_t* B,
                   size_t N, uint32_t inBit) {
    size_t ai = 0, bi = 0;
    for (size_t i = 0; i < 2*N; i++) {
        if (((i >> inBit) & 1) == 0) { if (ai < N) A[ai++] = in[i]; }
        else                         { if (bi < N) B[bi++] = in[i]; }
    }
}

/* ════════════════════════════════════════════════════════════════════
 * Barrett reduction — AVX2 for N >= 8, scalar fallback
 * ════════════════════════════════════════════════════════════════════ */
static inline uint64_t barrett_mu(uint32_t m) {
    return ((__uint128_t)1 << 64) / m;
}

static void barrett_mul_avx2(const uint32_t* A, const uint32_t* B,
                              uint32_t* C, size_t N, uint32_t mod) {
    uint64_t mu = barrett_mu(mod);
    __m256i vmu_lo = _mm256_set1_epi32((uint32_t)mu);
    __m256i vmu_hi = _mm256_set1_epi32((uint32_t)(mu >> 32));
    __m256i vmod   = _mm256_set1_epi64x((int64_t)mod);

    size_t i = 0;
    for (; i + 7 < N; i += 8) {
        __m256i va = _mm256_loadu_si256((const __m256i*)(A + i));
        __m256i vb = _mm256_loadu_si256((const __m256i*)(B + i));
        /* even lanes: 0,2,4,6 */
        __m256i prod_e = _mm256_mul_epu32(va, vb);
        /* odd lanes: 1,3,5,7 */
        __m256i va_o = _mm256_srli_epi64(va, 32);
        __m256i vb_o = _mm256_srli_epi64(vb, 32);
        __m256i prod_o = _mm256_mul_epu32(va_o, vb_o);

        /* Barrett: q = (prod * mu) >> 64, r = prod - q*mod */
        /* Even lanes */
        __m256i q_lo_e = _mm256_mul_epu32(prod_e, vmu_lo);
        __m256i q_hi_e = _mm256_mul_epu32(prod_e, vmu_hi);
        __m256i q_e = _mm256_add_epi64(_mm256_srli_epi64(q_lo_e, 32), q_hi_e);
        q_e = _mm256_srli_epi64(q_e, 32);
        __m256i r_e = _mm256_sub_epi64(prod_e, _mm256_mul_epu32(q_e, vmod));
        /* Correct */
        __m256i ge_e = _mm256_or_si256(
            _mm256_cmpgt_epi32(_mm256_shuffle_epi32(r_e, 0x08),
                               _mm256_shuffle_epi32(vmod, 0x08)),
            _mm256_cmpeq_epi32(_mm256_shuffle_epi32(r_e, 0x08),
                               _mm256_shuffle_epi32(vmod, 0x08)));

        /* Odd lanes — same */
        __m256i q_lo_o = _mm256_mul_epu32(prod_o, vmu_lo);
        __m256i q_hi_o = _mm256_mul_epu32(prod_o, vmu_hi);
        __m256i q_o = _mm256_add_epi64(_mm256_srli_epi64(q_lo_o, 32), q_hi_o);
        q_o = _mm256_srli_epi64(q_o, 32);
        __m256i r_o = _mm256_sub_epi64(prod_o, _mm256_mul_epu32(q_o, vmod));

        /* Pack even/odd results back to 32-bit — use scalar for correctness */
        uint64_t re[4], ro[4];
        _mm256_storeu_si256((__m256i*)re, r_e);
        _mm256_storeu_si256((__m256i*)ro, r_o);
        for (int k = 0; k < 4; k++) {
            uint32_t ve = (uint32_t)(re[k] % mod);
            uint32_t vo = (uint32_t)(ro[k] % mod);
            C[i + 2*k]     = ve;
            C[i + 2*k + 1] = vo;
        }
    }
    /* Scalar tail */
    for (; i < N; i++)
        C[i] = (uint32_t)((uint64_t)A[i] * B[i] % mod);
}

static void arith_scalar(const uint32_t* A, const uint32_t* B,
                         uint32_t* C, size_t N, int op, uint32_t mod) {
    for (size_t j = 0; j < N; j++) {
        uint64_t r;
        switch (op) {
        case OP_ADD: r = (uint64_t)A[j] + B[j]; break;
        case OP_SUB: r = (uint64_t)A[j] + mod - B[j]; break;
        case OP_MUL: r = (uint64_t)A[j] * B[j]; break;
        default: r = 0;
        }
        C[j] = (uint32_t)(mod ? r % mod : r);
    }
}

/* ════════════════════════════════════════════════════════════════════
 * nvmpy_op: the 6-op precompile
 *   in[2N] → out[N]
 *   gather by inBit, compute, return N results.
 *   For STACK: mod_or_K=K, param2=block.
 * ════════════════════════════════════════════════════════════════════ */
void nvmpy_op(const uint32_t* in, uint32_t* out, size_t two_n,
              uint32_t inBit, int op, uint32_t mod_or_K, uint32_t param2)
{
    size_t N = two_n / 2;
    uint32_t A[1024] __attribute__((aligned(32)));
    uint32_t B[1024] __attribute__((aligned(32)));

    gather(in, A, B, N, inBit);

    switch (op) {
    case OP_ADD:
    case OP_SUB:
        arith_scalar(A, B, out, N, op, mod_or_K);
        break;

    case OP_MUL:
        if (N >= 8 && mod_or_K > 0)
            barrett_mul_avx2(A, B, out, N, mod_or_K);
        else
            arith_scalar(A, B, out, N, op, mod_or_K);
        break;

    case OP_REPEAT: {
        size_t K = mod_or_K;
        if (K < 1 || K > N) K = N;
        for (size_t j = 0; j < N; j++)
            out[j] = A[(j * K) / N];
        break;
    }
    case OP_RESHAPE: {
        size_t K = mod_or_K;
        if (K < 2 || K > N || N % K != 0) K = N;
        size_t cols = N / K;
        for (size_t j = 0; j < N; j++)
            out[j] = A[(j % K) * cols + (j / K)];
        break;
    }
    case OP_STACK: {
        size_t K = mod_or_K;
        size_t block = param2;
        if (K < 2 || block < 1 || N % (K * block) != 0) { K = 2; block = 1; }
        size_t part_sz = N / K;
        for (size_t j = 0; j < N; j++) {
            size_t b     = j % block;
            size_t k_idx = (j / block) % K;
            size_t g_idx = j / (K * block);
            out[j] = A[k_idx * part_sz + g_idx * block + b];
        }
        break;
    }
    }
}

/* ════════════════════════════════════════════════════════════════════
 * Twiddle tables
 * ════════════════════════════════════════════════════════════════════ */
static uint32_t psi_rev[FALCON_N];
static uint32_t inv_psi_rev[FALCON_N];

static void init_twiddles(void) {
    for (int i = 0; i < FALCON_N; i++) {
        uint32_t br = bit_reverse(i, 9);
        psi_rev[i]     = (uint32_t)modpow(FALCON_PSI, br, FALCON_Q);
        inv_psi_rev[i] = (uint32_t)modpow(FALCON_INV, br, FALCON_Q);
    }
}

/* ════════════════════════════════════════════════════════════════════
 * NTT forward / inverse using only the 6 ops
 * ════════════════════════════════════════════════════════════════════ */
void ntt_forward(uint32_t* data) {
    uint32_t buf[2 * FALCON_N]  __attribute__((aligned(32)));
    uint32_t twiddles[FALCON_N] __attribute__((aligned(32)));
    uint32_t products[FALCON_N] __attribute__((aligned(32)));
    uint32_t sums[FALCON_N/2], diffs[FALCON_N/2];

    for (int layer = 0; layer < 9; layer++) {
        int s = 8 - layer;
        int groups = 1 << layer;
        int K = 2 * groups;
        int block = 1 << s;

        /* 1. REPEAT: build twiddles[N] from compact[K] */
        memset(buf, 0, sizeof(buf));
        for (int g = 0; g < groups; g++) {
            buf[2*g]     = 1;
            buf[2*g + 1] = psi_rev[groups + g];
        }
        nvmpy_op(buf, twiddles, 2 * FALCON_N, 9, OP_REPEAT, K, 0);

        /* 2. MUL: products = data * twiddles mod Q */
        memcpy(buf, data, FALCON_N * 4);
        memcpy(buf + FALCON_N, twiddles, FALCON_N * 4);
        nvmpy_op(buf, products, 2 * FALCON_N, 9, OP_MUL, FALCON_Q, 0);

        /* 3. ADD: sums = lo + hi (gather by bit s) */
        nvmpy_op(products, sums, FALCON_N, s, OP_ADD, FALCON_Q, 0);

        /* 4. SUB: diffs = lo - hi (gather by bit s) */
        nvmpy_op(products, diffs, FALCON_N, s, OP_SUB, FALCON_Q, 0);

        /* 5. STACK: merge [sums|diffs] → data */
        memset(buf, 0, sizeof(buf));
        memcpy(buf, sums, (FALCON_N/2) * 4);
        memcpy(buf + FALCON_N/2, diffs, (FALCON_N/2) * 4);
        nvmpy_op(buf, data, 2 * FALCON_N, 9, OP_STACK, 2, block);
    }
}

void ntt_inverse(uint32_t* data) {
    uint32_t buf[2 * FALCON_N]  __attribute__((aligned(32)));
    uint32_t merged[FALCON_N]   __attribute__((aligned(32)));
    uint32_t twiddles[FALCON_N] __attribute__((aligned(32)));
    uint32_t sums[FALCON_N/2], diffs[FALCON_N/2];

    for (int s = 0; s < 9; s++) {
        int groups = 1 << (8 - s);
        int K = 2 * groups;
        int block = 1 << s;

        /* 1. ADD: sums = lo + hi */
        nvmpy_op(data, sums, FALCON_N, s, OP_ADD, FALCON_Q, 0);

        /* 2. SUB: diffs = lo - hi */
        nvmpy_op(data, diffs, FALCON_N, s, OP_SUB, FALCON_Q, 0);

        /* 3. STACK: merge [sums|diffs] → merged */
        memset(buf, 0, sizeof(buf));
        memcpy(buf, sums, (FALCON_N/2) * 4);
        memcpy(buf + FALCON_N/2, diffs, (FALCON_N/2) * 4);
        nvmpy_op(buf, merged, 2 * FALCON_N, 9, OP_STACK, 2, block);

        /* 4. REPEAT: build inv_twiddles */
        memset(buf, 0, sizeof(buf));
        for (int g = 0; g < groups; g++) {
            buf[2*g]     = 1;
            buf[2*g + 1] = inv_psi_rev[groups + g];
        }
        nvmpy_op(buf, twiddles, 2 * FALCON_N, 9, OP_REPEAT, K, 0);

        /* 5. MUL: data = merged * twiddles mod Q */
        memcpy(buf, merged, FALCON_N * 4);
        memcpy(buf + FALCON_N, twiddles, FALCON_N * 4);
        nvmpy_op(buf, data, 2 * FALCON_N, 9, OP_MUL, FALCON_Q, 0);
    }

    /* Scale by N^-1 */
    for (int i = 0; i < FALCON_N; i++)
        data[i] = (uint32_t)((uint64_t)data[i] * FALCON_NINV % FALCON_Q);
}

/* ════════════════════════════════════════════════════════════════════
 * Tests
 * ════════════════════════════════════════════════════════════════════ */
static uint32_t rand32(uint64_t* state) {
    *state = *state * 6364136223846793005ULL + 1442695040888963407ULL;
    return (uint32_t)(*state >> 16) % FALCON_Q;
}

static int test_roundtrip(void) {
    printf("  Roundtrip (10 seeds)... ");
    for (int seed = 0; seed < 10; seed++) {
        uint64_t rng = seed * 1000 + 42;
        uint32_t poly[FALCON_N], data[FALCON_N];
        for (int i = 0; i < FALCON_N; i++) poly[i] = rand32(&rng);
        memcpy(data, poly, sizeof(data));
        ntt_forward(data);
        ntt_inverse(data);
        for (int i = 0; i < FALCON_N; i++) {
            if (data[i] != poly[i]) {
                printf("FAIL seed=%d idx=%d (got %u, want %u)\n",
                       seed, i, data[i], poly[i]);
                return 0;
            }
        }
    }
    printf("PASS\n"); return 1;
}

static int test_zero(void) {
    printf("  Zero... ");
    uint32_t data[FALCON_N] = {0};
    ntt_forward(data);
    for (int i = 0; i < FALCON_N; i++) {
        if (data[i] != 0) { printf("FAIL idx=%d val=%u\n", i, data[i]); return 0; }
    }
    printf("PASS\n"); return 1;
}

static int test_linearity(void) {
    printf("  Linearity (5 seeds)... ");
    for (int seed = 0; seed < 5; seed++) {
        uint64_t rng_a = seed * 7 + 1, rng_b = seed * 13 + 99;
        uint32_t a[FALCON_N], b[FALCON_N], ab[FALCON_N];
        uint32_t Na[FALCON_N], Nb[FALCON_N], Nab[FALCON_N];
        for (int i = 0; i < FALCON_N; i++) {
            a[i] = rand32(&rng_a);
            b[i] = rand32(&rng_b);
            ab[i] = (a[i] + b[i]) % FALCON_Q;
        }
        memcpy(Na, a, sizeof(a));   ntt_forward(Na);
        memcpy(Nb, b, sizeof(b));   ntt_forward(Nb);
        memcpy(Nab, ab, sizeof(ab)); ntt_forward(Nab);
        for (int i = 0; i < FALCON_N; i++) {
            uint32_t sum = (Na[i] + Nb[i]) % FALCON_Q;
            if (Nab[i] != sum) {
                printf("FAIL seed=%d idx=%d\n", seed, i); return 0;
            }
        }
    }
    printf("PASS\n"); return 1;
}

static int test_range(void) {
    printf("  Range... ");
    for (int seed = 0; seed < 10; seed++) {
        uint64_t rng = seed * 31 + 7;
        uint32_t data[FALCON_N];
        for (int i = 0; i < FALCON_N; i++) data[i] = rand32(&rng);
        ntt_forward(data);
        for (int i = 0; i < FALCON_N; i++) {
            if (data[i] >= FALCON_Q) {
                printf("FAIL seed=%d idx=%d val=%u\n", seed, i, data[i]); return 0;
            }
        }
    }
    printf("PASS\n"); return 1;
}

static int test_scaling(void) {
    printf("  Scaling (NTT(c*a) == c*NTT(a))... ");
    uint64_t rng = 42;
    uint32_t a[FALCON_N], ca[FALCON_N], Na[FALCON_N], Nca[FALCON_N];
    uint32_t c = 42;
    for (int i = 0; i < FALCON_N; i++) {
        a[i] = rand32(&rng);
        ca[i] = (uint32_t)((uint64_t)a[i] * c % FALCON_Q);
    }
    memcpy(Na, a, sizeof(a));    ntt_forward(Na);
    memcpy(Nca, ca, sizeof(ca)); ntt_forward(Nca);
    for (int i = 0; i < FALCON_N; i++) {
        uint32_t expected = (uint32_t)((uint64_t)Na[i] * c % FALCON_Q);
        if (Nca[i] != expected) {
            printf("FAIL idx=%d\n", i); return 0;
        }
    }
    printf("PASS\n"); return 1;
}

static int test_identity(void) {
    printf("  Identity (a * [1,0,...] == a)... ");
    uint64_t rng = 42;
    uint32_t a[FALCON_N], one[FALCON_N] = {1};
    uint32_t Na[FALCON_N], Nb[FALCON_N], Nc[FALCON_N], result[FALCON_N];
    for (int i = 0; i < FALCON_N; i++) a[i] = rand32(&rng);
    memcpy(Na, a, sizeof(a));   ntt_forward(Na);
    memcpy(Nb, one, sizeof(one)); ntt_forward(Nb);
    /* Pointwise mul */
    for (int i = 0; i < FALCON_N; i++)
        Nc[i] = (uint32_t)((uint64_t)Na[i] * Nb[i] % FALCON_Q);
    memcpy(result, Nc, sizeof(Nc)); ntt_inverse(result);
    for (int i = 0; i < FALCON_N; i++) {
        if (result[i] != a[i]) {
            printf("FAIL idx=%d\n", i); return 0;
        }
    }
    printf("PASS\n"); return 1;
}

static int test_stack_basic(void) {
    printf("  STACK basic... ");
    /* block=1: [S0,S1,S2,S3,D0,D1,D2,D3] → [S0,D0,S1,D1,S2,D2,S3,D3] */
    uint32_t in16[16] = {10,20,30,40, 100,200,300,400, 0,0,0,0,0,0,0,0};
    uint32_t out[8];
    nvmpy_op(in16, out, 16, 3, OP_STACK, 2, 1);
    uint32_t exp1[] = {10,100,20,200,30,300,40,400};
    for (int i = 0; i < 8; i++) {
        if (out[i] != exp1[i]) {
            printf("FAIL block=1 idx=%d (got %u want %u)\n", i, out[i], exp1[i]);
            return 0;
        }
    }
    /* block=2: → [S0,S1,D0,D1,S2,S3,D2,D3] */
    nvmpy_op(in16, out, 16, 3, OP_STACK, 2, 2);
    uint32_t exp2[] = {10,20,100,200,30,40,300,400};
    for (int i = 0; i < 8; i++) {
        if (out[i] != exp2[i]) {
            printf("FAIL block=2 idx=%d (got %u want %u)\n", i, out[i], exp2[i]);
            return 0;
        }
    }
    /* block=4: identity → [S0..S3,D0..D3] */
    nvmpy_op(in16, out, 16, 3, OP_STACK, 2, 4);
    uint32_t exp3[] = {10,20,30,40,100,200,300,400};
    for (int i = 0; i < 8; i++) {
        if (out[i] != exp3[i]) {
            printf("FAIL block=4 idx=%d (got %u want %u)\n", i, out[i], exp3[i]);
            return 0;
        }
    }
    printf("PASS\n"); return 1;
}

static int test_deterministic(void) {
    printf("  Deterministic... ");
    uint32_t a[FALCON_N], r1[FALCON_N], r2[FALCON_N];
    for (int i = 0; i < FALCON_N; i++) a[i] = (i * 37 + 5) % FALCON_Q;
    memcpy(r1, a, sizeof(a)); ntt_forward(r1);
    memcpy(r2, a, sizeof(a)); ntt_forward(r2);
    for (int i = 0; i < FALCON_N; i++) {
        if (r1[i] != r2[i]) { printf("FAIL\n"); return 0; }
    }
    printf("PASS\n"); return 1;
}

int main(void) {
    init_twiddles();
    printf("═══ NVMpy NTT Test (6 ops: ADD SUB MUL REPEAT RESHAPE STACK) ═══\n");
    int pass = 0, total = 0;
    total++; pass += test_stack_basic();
    total++; pass += test_roundtrip();
    total++; pass += test_zero();
    total++; pass += test_linearity();
    total++; pass += test_range();
    total++; pass += test_scaling();
    total++; pass += test_identity();
    total++; pass += test_deterministic();
    printf("═══ %d/%d passed ═══\n", pass, total);
    return pass == total ? 0 : 1;
}
