/*
 * precompile_fast.c -- VECOP AVX2 precompile (Barrett) with fast-path g/s
 *
 * Same specification as precompile.c — same function signature,
 * same semantics, same results. Only the implementation differs:
 *
 *   1. Identity fast-path (inBit = outBit = log2(N)):
 *      Zero allocation — reads A/B directly from in[0..N-1] / in[N..2N-1].
 *
 *   2. Block fast-path (bit >= 3): memcpy of aligned blocks.
 *
 *   3. AVX2 shuffle fast-path (bit 0, 1, 2): vperm + extract/blend.
 *
 *   4. Stack allocation for N <= 512 (eliminates malloc overhead in NTT).
 */

#include <immintrin.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>

typedef enum { OP_ADD = 0, OP_SUB = 1, OP_MUL = 2, OP_DOT = 3, OP_PERMUTE = 4, OP_WHERE = 5, OP_REPEAT = 6, OP_RESHAPE = 7, OP_STACK = 8 } vecop_t;

/* -----------------------------------------------------------------------
 * Barrett precomputation: mu = floor(2^64 / m)
 * --------------------------------------------------------------------- */
static uint64_t barrett_mu(uint32_t m)
{
    if (m <= 1) return 0;
    __uint128_t one = 1;
    return (uint64_t)((one << 64) / m);
}

/* -----------------------------------------------------------------------
 * AVX2 Barrett reduction of 4 x uint64 mod m (32-bit)
 * --------------------------------------------------------------------- */
static inline __m256i barrett_reduce_4x64(
    __m256i v_prod,
    __m256i v_mu_lo, __m256i v_mu_hi,
    __m256i v_mod64)
{
    __m256i lo_mask = _mm256_set1_epi64x(0xFFFFFFFF);
    __m256i p_lo = _mm256_and_si256(v_prod, lo_mask);
    __m256i p_hi = _mm256_srli_epi64(v_prod, 32);

    __m256i q = _mm256_mul_epu32(p_hi, v_mu_hi);
    q = _mm256_add_epi64(q, _mm256_srli_epi64(
            _mm256_mul_epu32(p_hi, v_mu_lo), 32));
    q = _mm256_add_epi64(q, _mm256_srli_epi64(
            _mm256_mul_epu32(p_lo, v_mu_hi), 32));

    __m256i r = _mm256_sub_epi64(v_prod, _mm256_mul_epu32(q, v_mod64));

    __m256i r_sub, uf, fixup;
    r_sub = _mm256_sub_epi64(r, v_mod64);
    uf    = _mm256_srli_epi64(r_sub, 63);
    fixup = _mm256_mul_epu32(uf, v_mod64);
    r     = _mm256_add_epi64(r_sub, fixup);

    r_sub = _mm256_sub_epi64(r, v_mod64);
    uf    = _mm256_srli_epi64(r_sub, 63);
    fixup = _mm256_mul_epu32(uf, v_mod64);
    r     = _mm256_add_epi64(r_sub, fixup);

    return r;
}

static inline __m256i cond_sub_once(__m256i r, __m256i v_mod64)
{
    __m256i r_sub = _mm256_sub_epi64(r, v_mod64);
    __m256i uf    = _mm256_srli_epi64(r_sub, 63);
    __m256i fixup = _mm256_mul_epu32(uf, v_mod64);
    return _mm256_add_epi64(r_sub, fixup);
}

static inline __m256i recombine_eo(__m256i r_e, __m256i r_o)
{
    __m256i lo_mask = _mm256_set1_epi64x(0xFFFFFFFF);
    r_e = _mm256_and_si256(r_e, lo_mask);
    r_o = _mm256_slli_epi64(_mm256_and_si256(r_o, lo_mask), 32);
    return _mm256_or_si256(r_e, r_o);
}

/* -----------------------------------------------------------------------
 * Fast gather: split in[0..2N-1] into A[0..N-1] and B[0..N-1]
 * --------------------------------------------------------------------- */
static void fast_gather(uint32_t* restrict A, uint32_t* restrict B,
                        const uint32_t* restrict in,
                        size_t N, uint32_t bit)
{
    size_t total = 2 * N;

    if (bit >= 3) {
        size_t block = (size_t)1 << bit;
        if (block >= N) {
            memcpy(A, in, N * sizeof(uint32_t));
            memcpy(B, in + N, N * sizeof(uint32_t));
        } else {
            size_t ai = 0, bi = 0;
            for (size_t i = 0; i < total; i += 2 * block) {
                memcpy(A + ai, in + i, block * sizeof(uint32_t));
                memcpy(B + bi, in + i + block, block * sizeof(uint32_t));
                ai += block;
                bi += block;
            }
        }
        return;
    }

    __m256i perm;
    if (bit == 0)
        perm = _mm256_setr_epi32(0, 2, 4, 6, 1, 3, 5, 7);
    else if (bit == 1)
        perm = _mm256_setr_epi32(0, 1, 4, 5, 2, 3, 6, 7);
    else
        perm = _mm256_setzero_si256(); /* unused for bit==2 */

    size_t ai = 0, bi = 0;
    size_t j = 0;
    for (; j + 8 <= total; j += 8) {
        __m256i v = _mm256_loadu_si256((const __m256i*)(in + j));
        if (bit == 2) {
            _mm_storeu_si128((__m128i*)(A + ai), _mm256_castsi256_si128(v));
            _mm_storeu_si128((__m128i*)(B + bi), _mm256_extracti128_si256(v, 1));
        } else {
            __m256i s = _mm256_permutevar8x32_epi32(v, perm);
            _mm_storeu_si128((__m128i*)(A + ai), _mm256_castsi256_si128(s));
            _mm_storeu_si128((__m128i*)(B + bi), _mm256_extracti128_si256(s, 1));
        }
        ai += 4;
        bi += 4;
    }
    for (; j < total; j++) {
        if (((j >> bit) & 1) == 0) A[ai++] = in[j];
        else                        B[bi++] = in[j];
    }
}

/* -----------------------------------------------------------------------
 * Fast scatter: write C[0..N-1] into out at positions where
 * (index >> bit) & 1 == side.
 * --------------------------------------------------------------------- */
static void fast_scatter(uint32_t* restrict out,
                         const uint32_t* restrict C,
                         size_t N, uint32_t bit, uint32_t side)
{
    size_t total = 2 * N;

    if (bit >= 3) {
        size_t block = (size_t)1 << bit;
        if (block >= N) {
            memcpy(out + (side ? N : 0), C, N * sizeof(uint32_t));
        } else {
            size_t ci = 0;
            size_t offset = side ? block : 0;
            for (size_t i = 0; i < total; i += 2 * block) {
                memcpy(out + i + offset, C + ci, block * sizeof(uint32_t));
                ci += block;
            }
        }
        return;
    }

    size_t ci = 0;
    size_t j = 0;

    if (bit == 0) {
        __m256i expand = _mm256_setr_epi32(0, 0, 1, 1, 2, 2, 3, 3);
        for (; j + 8 <= total; j += 8, ci += 4) {
            __m256i v_out = _mm256_loadu_si256((const __m256i*)(out + j));
            __m128i c4 = _mm_loadu_si128((const __m128i*)(C + ci));
            __m256i c256 = _mm256_castsi128_si256(c4);
            __m256i c_exp = _mm256_permutevar8x32_epi32(c256, expand);
            __m256i result;
            if (side == 0)
                result = _mm256_blend_epi32(c_exp, v_out, 0xAA);
            else
                result = _mm256_blend_epi32(v_out, c_exp, 0xAA);
            _mm256_storeu_si256((__m256i*)(out + j), result);
        }
    } else if (bit == 1) {
        __m256i expand = _mm256_setr_epi32(0, 1, 0, 1, 2, 3, 2, 3);
        for (; j + 8 <= total; j += 8, ci += 4) {
            __m256i v_out = _mm256_loadu_si256((const __m256i*)(out + j));
            __m128i c4 = _mm_loadu_si128((const __m128i*)(C + ci));
            __m256i c256 = _mm256_castsi128_si256(c4);
            __m256i c_exp = _mm256_permutevar8x32_epi32(c256, expand);
            __m256i result;
            if (side == 0)
                result = _mm256_blend_epi32(c_exp, v_out, 0xCC);
            else
                result = _mm256_blend_epi32(v_out, c_exp, 0xCC);
            _mm256_storeu_si256((__m256i*)(out + j), result);
        }
    } else { /* bit == 2 */
        for (; j + 8 <= total; j += 8, ci += 4) {
            __m128i c4 = _mm_loadu_si128((const __m128i*)(C + ci));
            __m256i v_out = _mm256_loadu_si256((const __m256i*)(out + j));
            __m256i result;
            if (side == 0)
                result = _mm256_inserti128_si256(v_out, c4, 0);
            else
                result = _mm256_inserti128_si256(v_out, c4, 1);
            _mm256_storeu_si256((__m256i*)(out + j), result);
        }
    }

    for (; j < total; j++) {
        if (((j >> bit) & 1) == side)
            out[j] = C[ci++];
    }
}

/* -----------------------------------------------------------------------
 * Kernel: apply op to A[0..N-1], B[0..N-1] → C[0..N-1]
 * --------------------------------------------------------------------- */
static void kernel_barrett(
    const uint32_t* restrict A,
    const uint32_t* restrict B,
    uint32_t* restrict C,
    size_t N,
    vecop_t op, int has_mod, uint32_t modulus,
    __m256i v_mu_lo, __m256i v_mu_hi, __m256i v_mod64)
{
    size_t j = 0;
    for (; j + 8 <= N; j += 8) {
        __m256i va = _mm256_loadu_si256((const __m256i*)(A + j));
        __m256i vb = _mm256_loadu_si256((const __m256i*)(B + j));
        __m256i vc;

        if (!has_mod) {
            if      (op == OP_ADD) vc = _mm256_add_epi32(va, vb);
            else if (op == OP_SUB) vc = _mm256_sub_epi32(va, vb);
            else                   vc = _mm256_mullo_epi32(va, vb);
        } else {
            __m256i lo_mask = _mm256_set1_epi64x(0xFFFFFFFF);
            if (op == OP_ADD) {
                __m256i sum_e = _mm256_add_epi64(
                    _mm256_and_si256(va, lo_mask), _mm256_and_si256(vb, lo_mask));
                __m256i sum_o = _mm256_add_epi64(
                    _mm256_srli_epi64(va, 32), _mm256_srli_epi64(vb, 32));
                vc = recombine_eo(
                    barrett_reduce_4x64(sum_e, v_mu_lo, v_mu_hi, v_mod64),
                    barrett_reduce_4x64(sum_o, v_mu_lo, v_mu_hi, v_mod64));
            } else if (op == OP_SUB) {
                __m256i a_e = _mm256_and_si256(va, lo_mask);
                __m256i b_e = _mm256_and_si256(vb, lo_mask);
                __m256i a_o = _mm256_srli_epi64(va, 32);
                __m256i b_o = _mm256_srli_epi64(vb, 32);
                /* a + mod - b: always >= 0, max < 2^33, same as ADD */
                __m256i diff_e = _mm256_sub_epi64(
                    _mm256_add_epi64(a_e, v_mod64), b_e);
                __m256i diff_o = _mm256_sub_epi64(
                    _mm256_add_epi64(a_o, v_mod64), b_o);
                vc = recombine_eo(
                    barrett_reduce_4x64(diff_e, v_mu_lo, v_mu_hi, v_mod64),
                    barrett_reduce_4x64(diff_o, v_mu_lo, v_mu_hi, v_mod64));
            } else {
                __m256i prod_e = _mm256_mul_epu32(va, vb);
                __m256i prod_o = _mm256_mul_epu32(
                    _mm256_srli_epi64(va, 32), _mm256_srli_epi64(vb, 32));
                vc = recombine_eo(
                    barrett_reduce_4x64(prod_e, v_mu_lo, v_mu_hi, v_mod64),
                    barrett_reduce_4x64(prod_o, v_mu_lo, v_mu_hi, v_mod64));
            }
        }
        _mm256_storeu_si256((__m256i*)(C + j), vc);
    }

    for (; j < N; j++) {
        uint64_t r;
        if (op == OP_ADD) {
            r = (uint64_t)A[j] + (uint64_t)B[j];
        } else if (op == OP_SUB) {
            if (has_mod) {
                r = (uint64_t)A[j] + (uint64_t)modulus - (uint64_t)B[j];
            } else {
                r = (uint64_t)(uint32_t)(A[j] - B[j]);
            }
        } else {
            r = (uint64_t)A[j] * (uint64_t)B[j];
        }
        C[j] = has_mod ? (uint32_t)(r % modulus) : (uint32_t)(r & 0xFFFFFFFFu);
    }
}

/* -----------------------------------------------------------------------
 * Main entry point
 * --------------------------------------------------------------------- */
void vecop_precompile_avx2(
    const uint32_t* in,
    uint32_t*       out,
    size_t          N,
    uint32_t        inIndexBit,
    uint32_t        outIndexBit,
    uint32_t        outSide,
    vecop_t         op,
    uint32_t        modulus)
{
    size_t total = 2 * N;
    /* outSide 0/1: copy input→output (preserve other side)
     * outSide 2/3: no copy (other side stays zero) */
    if (outSide < 2)
        memcpy(out, in, total * sizeof(uint32_t));
    uint32_t side = outSide & 1;

    uint64_t mu = modulus ? barrett_mu(modulus) : 0;
    __m256i v_mu_lo = _mm256_set1_epi32((int32_t)(uint32_t)(mu));
    __m256i v_mu_hi = _mm256_set1_epi32((int32_t)(uint32_t)(mu >> 32));
    __m256i v_mod64 = _mm256_set1_epi64x((int64_t)(uint64_t)modulus);
    int has_mod = (modulus != 0);

    /* ================================================================
     * Identity fast-path: inBit = outBit = log2(N)
     * ================================================================ */
    int in_identity  = (N > 0) && (((size_t)1 << inIndexBit) == N);
    int out_identity = (N > 0) && (((size_t)1 << outIndexBit) == N);

    if (in_identity && out_identity && op != OP_DOT && op != OP_PERMUTE && op != OP_REPEAT) {
        const uint32_t* A = in;
        const uint32_t* B = in + N;
        uint32_t* C = out + (side ? N : 0);
        kernel_barrett(A, B, C, N, op, has_mod, modulus,
                       v_mu_lo, v_mu_hi, v_mod64);
        return;
    }

    /* ================================================================
     * General path with fast gather/scatter + stack alloc
     * ================================================================ */
#define STACK_THRESHOLD 512
    uint32_t A_stack[(STACK_THRESHOLD + 8)] __attribute__((aligned(32)));
    uint32_t B_stack[(STACK_THRESHOLD + 8)] __attribute__((aligned(32)));
    uint32_t C_stack[(STACK_THRESHOLD + 8)] __attribute__((aligned(32)));

    uint32_t* A;
    uint32_t* B;
    uint32_t* C;
    int heap_alloc = 0;

    if (N <= STACK_THRESHOLD) {
        A = A_stack; B = B_stack; C = C_stack;
    } else {
        A = (uint32_t*)aligned_alloc(32, (N + 8) * sizeof(uint32_t));
        B = (uint32_t*)aligned_alloc(32, (N + 8) * sizeof(uint32_t));
        C = (uint32_t*)aligned_alloc(32, (N + 8) * sizeof(uint32_t));
        heap_alloc = 1;
    }

    memset(A + N, 0, 8 * sizeof(uint32_t));
    memset(B + N, 0, 8 * sizeof(uint32_t));
    memset(C,     0, (N + 8) * sizeof(uint32_t));

    fast_gather(A, B, in, N, inIndexBit);

    /* OP_DOT */
    if (op == OP_DOT) {
        __m256i acc_e = _mm256_setzero_si256();
        __m256i acc_o = _mm256_setzero_si256();
        size_t j = 0;
        for (; j + 8 <= N; j += 8) {
            __m256i va = _mm256_loadu_si256((const __m256i*)(A + j));
            __m256i vb = _mm256_loadu_si256((const __m256i*)(B + j));
            acc_e = _mm256_add_epi64(acc_e, _mm256_mul_epu32(va, vb));
            acc_o = _mm256_add_epi64(acc_o,
                _mm256_mul_epu32(_mm256_srli_epi64(va, 32),
                                 _mm256_srli_epi64(vb, 32)));
        }
        __m256i acc = _mm256_add_epi64(acc_e, acc_o);
        __m128i lo128 = _mm256_castsi256_si128(acc);
        __m128i hi128 = _mm256_extracti128_si256(acc, 1);
        __m128i sum2  = _mm_add_epi64(lo128, hi128);
        __m128i sum1  = _mm_add_epi64(sum2, _mm_srli_si128(sum2, 8));
        uint64_t dot  = (uint64_t)_mm_extract_epi64(sum1, 0);
        for (; j < N; j++)
            dot += (uint64_t)A[j] * (uint64_t)B[j];
        C[0] = has_mod ? (uint32_t)(dot % modulus) : (uint32_t)(dot & 0xFFFFFFFFu);
        for (size_t k = 1; k < N; k++) C[k] = 0;
        goto do_scatter;
    }

    /* OP_PERMUTE: C[j] = B[A[j]]  (A = indices, B = data, OOB → 0) */
    if (op == OP_PERMUTE) {
        for (size_t j = 0; j < N; j++) {
            uint32_t idx = A[j];
            C[j] = (idx < (uint32_t)N) ? B[idx] : 0;
        }
        goto do_scatter;
    }

    /* OP_REPEAT: C[j] = A[(j * K) / N], K = modulus field */
    if (op == OP_REPEAT) {
        uint32_t K = modulus;
        if (K == 0 || K > (uint32_t)N) K = (uint32_t)N;
        for (size_t j = 0; j < N; j++) {
            C[j] = A[(j * K) / N];
        }
        goto do_scatter;
    }

    /* OP_RESHAPE: transpose reshape(K, N/K) → (N/K, K), flatten
     * C[j] = A[(j % K) * (N/K) + (j / K)]
     * K = modulus field; must divide N, K >= 2 */
    if (op == OP_RESHAPE) {
        uint32_t K = modulus;
        if (K < 2 || K > (uint32_t)N || (N % K) != 0) K = (uint32_t)N;
        uint32_t cols = (uint32_t)N / K;
        /* AVX2 gather path for large N */
        if (N >= 8 && cols >= 1) {
            size_t j = 0;
            /* Use scalar — the index pattern is irregular, gather would need
             * vgatherdps with computed indices. For memcpy-bound workloads
             * the scalar loop with L1-resident data is nearly as fast. */
            for (; j < N; j++) {
                C[j] = A[(j % K) * cols + (j / K)];
            }
        } else {
            for (size_t j = 0; j < N; j++) {
                C[j] = A[(j % K) * cols + (j / K)];
            }
        }
        goto do_scatter;
    }

    /* ADD / SUB / MUL */
    kernel_barrett(A, B, C, N, op, has_mod, modulus,
                   v_mu_lo, v_mu_hi, v_mod64);

do_scatter:
    fast_scatter(out, C, N, outIndexBit, side);

    if (heap_alloc) { free(A); free(B); free(C); }
}

/* -----------------------------------------------------------------------
 * WHERE: mask-based mux.  C[j] = mask_bit(j) ? B[j] : A[j]
 *
 * mask is 32 bytes (256 bits max).
 * Bit (7 - j%8) of byte (j/8) selects B when 1, A when 0.
 * Same gather/scatter as all other ops.
 * --------------------------------------------------------------------- */
void vecop_where(
    const uint32_t* in,
    uint32_t*       out,
    size_t          N,
    uint32_t        inIndexBit,
    uint32_t        outIndexBit,
    uint32_t        outSide,
    const uint8_t*  mask)
{
    size_t total = 2 * N;
    /* outSide 0/1: copy input→output (preserve other side)
     * outSide 2/3: no copy (other side stays zero) */
    if (outSide < 2)
        memcpy(out, in, total * sizeof(uint32_t));
    uint32_t side = outSide & 1;

#define WHERE_STACK 512
    uint32_t A_s[WHERE_STACK + 8] __attribute__((aligned(32)));
    uint32_t B_s[WHERE_STACK + 8] __attribute__((aligned(32)));
    uint32_t C_s[WHERE_STACK + 8] __attribute__((aligned(32)));

    uint32_t *A = A_s, *B = B_s, *C = C_s;
    int heap = 0;
    if (N > WHERE_STACK) {
        A = (uint32_t*)aligned_alloc(32, (N + 8) * sizeof(uint32_t));
        B = (uint32_t*)aligned_alloc(32, (N + 8) * sizeof(uint32_t));
        C = (uint32_t*)aligned_alloc(32, (N + 8) * sizeof(uint32_t));
        heap = 1;
    }

    fast_gather(A, B, in, N, inIndexBit);

    for (size_t j = 0; j < N; j++) {
        size_t byte_idx = (j % 256) / 8;
        size_t bit_idx  = 7 - (j % 8);
        int sel = (mask[byte_idx] >> bit_idx) & 1;
        C[j] = sel ? B[j] : A[j];
    }

    fast_scatter(out, C, N, outIndexBit, side);
    if (heap) { free(A); free(B); free(C); }
}

/* -----------------------------------------------------------------------
 * SIMPLIFIED INTERFACE: input 2N, output N (no scatter, no copy)
 *
 * vecop_simple() takes 2N uint32 input, gathers by inBit into A[N]/B[N],
 * computes C[N], writes C directly to out[0..N-1].
 * No outBit, no outSide, no memcpy of the other side.
 * --------------------------------------------------------------------- */
void vecop_simple(
    const uint32_t* in,
    uint32_t*       out,
    size_t          N,
    uint32_t        inIndexBit,
    vecop_t         op,
    uint32_t        modulus)
{
    size_t total = 2 * N;

    /* ── Gather ────────────────────────────────────────────── */
#define SIMPLE_STACK 512
    uint32_t A_s[SIMPLE_STACK + 8] __attribute__((aligned(32)));
    uint32_t B_s[SIMPLE_STACK + 8] __attribute__((aligned(32)));

    uint32_t *A = A_s, *B = B_s;
    int heap = 0;
    if (N > SIMPLE_STACK) {
        A = (uint32_t*)aligned_alloc(32, (N + 8) * sizeof(uint32_t));
        B = (uint32_t*)aligned_alloc(32, (N + 8) * sizeof(uint32_t));
        heap = 1;
    }

    fast_gather(A, B, in, N, inIndexBit);

    /* ── Compute C ─────────────────────────────────────────── */
    if (op == OP_REPEAT) {
        size_t K = modulus;
        if (K < 1 || K > N) K = N;
        for (size_t j = 0; j < N; j++)
            out[j] = A[(j * K) / N];
    } else if (op == OP_RESHAPE) {
        size_t K = modulus;
        if (K < 2 || K > N || N % K != 0) K = N;
        size_t cols = N / K;
        for (size_t j = 0; j < N; j++)
            out[j] = A[(j % K) * cols + (j / K)];
    } else if (op == OP_STACK) {
        /* STACK(K, block): interpret A[N] as (K, G, block) where G = N/(K*block),
         * transpose axes 0 and 1 → (G, K, block), flatten.
         * mod encodes: K in lower 16 bits, block in upper 16 bits.
         * C[j] = A[(j/block%K)*(N/K) + (j/(K*block))*block + j%block]
         *
         * Optimized for K=2, block=power-of-2 (NTT butterfly merge). */
        size_t K = modulus & 0xFFFF;
        size_t block = modulus >> 16;
        if (K < 2 || block < 1 || N % (K * block) != 0) { K = 2; block = 1; }

        if (K == 2 && block >= 1 && (block & (block - 1)) == 0) {
            /* Fast path: K=2, block is power of 2.
             * A = [lo(N/2) | hi(N/2)]
             * out = interleave blocks: [lo_g0, hi_g0, lo_g1, hi_g1, ...] */
            size_t half = N / 2;
            size_t G = half / block;

            if (block == 1) {
                /* block=1: element interleave [lo0,hi0,lo1,hi1,...]
                 * Use AVX2 unpack to interleave 8 pairs at a time */
                size_t i = 0;
                for (; i + 7 < half; i += 8) {
                    __m256i lo = _mm256_loadu_si256((const __m256i*)(A + i));
                    __m256i hi = _mm256_loadu_si256((const __m256i*)(A + half + i));
                    /* unpacklo/hi interleave 32-bit lanes within 128-bit halves */
                    __m256i a = _mm256_unpacklo_epi32(lo, hi);  /* l0,h0,l1,h1 | l4,h4,l5,h5 */
                    __m256i b = _mm256_unpackhi_epi32(lo, hi);  /* l2,h2,l3,h3 | l6,h6,l7,h7 */
                    /* permute to fix cross-lane: want l0,h0,l1,h1,l2,h2,l3,h3 */
                    __m256i r0 = _mm256_permute2x128_si256(a, b, 0x20); /* lo128(a)|lo128(b) */
                    __m256i r1 = _mm256_permute2x128_si256(a, b, 0x31); /* hi128(a)|hi128(b) */
                    _mm256_storeu_si256((__m256i*)(out + 2*i),     r0);
                    _mm256_storeu_si256((__m256i*)(out + 2*i + 8), r1);
                }
                for (; i < half; i++) {
                    out[2*i]     = A[i];
                    out[2*i + 1] = A[half + i];
                }
            } else if (block == 2) {
                /* block=2: copy pairs directly */
                for (size_t g = 0; g < G; g++) {
                    out[g*4]     = A[g*2];
                    out[g*4 + 1] = A[g*2 + 1];
                    out[g*4 + 2] = A[half + g*2];
                    out[g*4 + 3] = A[half + g*2 + 1];
                }
            } else if (block == 4) {
                /* block=4: copy quads directly */
                for (size_t g = 0; g < G; g++) {
                    const uint32_t *lo = A + g*4;
                    const uint32_t *hi = A + half + g*4;
                    uint32_t *d = out + g*8;
                    d[0]=lo[0]; d[1]=lo[1]; d[2]=lo[2]; d[3]=lo[3];
                    d[4]=hi[0]; d[5]=hi[1]; d[6]=hi[2]; d[7]=hi[3];
                }
            } else if (block <= 16) {
                /* block=8,16: AVX2 direct copy (1-2 vectors per block) */
                for (size_t g = 0; g < G; g++) {
                    const uint32_t *lo_src = A + g * block;
                    const uint32_t *hi_src = A + half + g * block;
                    uint32_t *lo_dst = out + g * 2 * block;
                    uint32_t *hi_dst = lo_dst + block;
                    _mm256_storeu_si256((__m256i*)lo_dst,
                        _mm256_loadu_si256((const __m256i*)lo_src));
                    _mm256_storeu_si256((__m256i*)hi_dst,
                        _mm256_loadu_si256((const __m256i*)hi_src));
                    if (block == 16) {
                        _mm256_storeu_si256((__m256i*)(lo_dst + 8),
                            _mm256_loadu_si256((const __m256i*)(lo_src + 8)));
                        _mm256_storeu_si256((__m256i*)(hi_dst + 8),
                            _mm256_loadu_si256((const __m256i*)(hi_src + 8)));
                    }
                }
            } else if (block >= 32) {
                if (block == half) {
                    /* block=half (s=log2(N)-1): identity — just copy */
                    memcpy(out, A, N * sizeof(uint32_t));
                } else {
                    /* block=32..half/2: use libc memcpy (optimized with prefetch) */
                    size_t bytes = block * sizeof(uint32_t);
                    for (size_t g = 0; g < G; g++) {
                        memcpy(out + g*2*block,        A + g*block,         bytes);
                        memcpy(out + g*2*block + block, A + half + g*block, bytes);
                    }
                }
            }
        } else {
            /* General fallback */
            size_t part_sz = N / K;
            for (size_t j = 0; j < N; j++) {
                size_t b     = j % block;
                size_t k_idx = (j / block) % K;
                size_t g_idx = j / (K * block);
                out[j] = A[k_idx * part_sz + g_idx * block + b];
            }
        }
    } else {
        /* ADD, SUB, MUL — use Barrett kernel */
        uint64_t mu = modulus ? barrett_mu(modulus) : 0;
        __m256i v_mu_lo = _mm256_set1_epi32((int32_t)(uint32_t)(mu));
        __m256i v_mu_hi = _mm256_set1_epi32((int32_t)(uint32_t)(mu >> 32));
        __m256i v_mod64 = _mm256_set1_epi64x((int64_t)(uint64_t)modulus);
        int has_mod = (modulus != 0);

        kernel_barrett(A, B, out, N, op, has_mod, modulus,
                       v_mu_lo, v_mu_hi, v_mod64);
    }

    if (heap) { free(A); free(B); }
}
