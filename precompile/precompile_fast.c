/*
 * precompile_fast.c -- VECOP C/AVX2 kernel for the precompile at 0x20.
 *
 * Entry points: vecop_run_be (big-endian byte buffers, used by Run and by
 * the VECOP opcode) and vecop_simple (native uint32 lanes, kept for tests).
 * Bit-exact with the pure Go kernel vecOpKernelGo of contracts_vecop.go on
 * every input accepted by vecOpParseInput:
 *
 *   - N is a power of two, 1 <= N <= VECOP_MAX_N;
 *   - inIndexBit <= log2(N);
 *   - lanes and modulus are arbitrary 32-bit values (inputs need not be
 *     reduced): ADD, SUB, MUL and DOT return the exact residue modulo m,
 *     or wrap modulo 2^32 when m = 0.
 *
 * vecop_simple re-checks the shape and returns a negative code instead of
 * reading or writing out of bounds. WHERE is computed in Go on every build.
 *
 * Reduction: x mod m for x < 2^32 * m with mu = floor(2^64 / m), the high
 * 64 bits of x * mu computed exactly from four 32x32 products. The quotient
 * estimate is then floor(x/m) or floor(x/m) - 1, so one conditional
 * subtraction gives the residue. Inputs are first reduced (x = lane < 2^32),
 * so a product of two residues is below m^2 < 2^32 * m.
 */

#include <immintrin.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef enum { OP_ADD = 0, OP_SUB = 1, OP_MUL = 2, OP_DOT = 3, OP_PERMUTE = 4,
               OP_WHERE = 5, OP_REPEAT = 6, OP_RESHAPE = 7, OP_STACK = 8 } vecop_t;

/* keep in sync with precompile_fast.h and contracts_vecop.go */
#define VECOP_MAX_LOG_N 16
#define VECOP_MAX_N     ((size_t)1 << VECOP_MAX_LOG_N)
#define VECOP_OK          0
#define VECOP_ERR_SHAPE  -1
#define VECOP_ERR_INBIT  -2
#define VECOP_ERR_OP     -3
#define VECOP_ERR_ALLOC  -4

#define STACK_LANES 512

/* ---------------------------------------------------------------------
 * Modular reduction
 * ------------------------------------------------------------------- */

/* m >= 2 */
static uint64_t barrett_mu(uint32_t m)
{
    return (uint64_t)(((__uint128_t)1 << 64) / m);
}

/* r in [0, 2m), m < 2^32  ->  r mod m */
static inline __m256i cond_sub_once(__m256i r, __m256i m64)
{
    __m256i r_sub = _mm256_sub_epi64(r, m64);
    __m256i uf    = _mm256_srli_epi64(r_sub, 63);
    return _mm256_add_epi64(r_sub, _mm256_mul_epu32(uf, m64));
}

/* x mod m for 4 x uint64, x < 2^32 * m, 2 <= m < 2^32 */
static inline __m256i reduce_exact(__m256i x, __m256i mu_lo, __m256i mu_hi, __m256i m64)
{
    const __m256i lo32 = _mm256_set1_epi64x(0xFFFFFFFF);
    __m256i x_lo = _mm256_and_si256(x, lo32);
    __m256i x_hi = _mm256_srli_epi64(x, 32);
    __m256i ll = _mm256_mul_epu32(x_lo, mu_lo);
    __m256i lh = _mm256_mul_epu32(x_lo, mu_hi);
    __m256i hl = _mm256_mul_epu32(x_hi, mu_lo);
    __m256i hh = _mm256_mul_epu32(x_hi, mu_hi);
    /* hi64(x * mu) = hh + hi32(lh) + hi32(hl) + hi32(lo32(lh) + lo32(hl) + hi32(ll)) */
    __m256i mid = _mm256_add_epi64(_mm256_srli_epi64(ll, 32),
                  _mm256_add_epi64(_mm256_and_si256(lh, lo32), _mm256_and_si256(hl, lo32)));
    __m256i q = _mm256_add_epi64(hh,
                _mm256_add_epi64(_mm256_srli_epi64(lh, 32),
                _mm256_add_epi64(_mm256_srli_epi64(hl, 32), _mm256_srli_epi64(mid, 32))));
    /* q < 2^32, x - q*m in [0, 2m) */
    __m256i r = _mm256_sub_epi64(x, _mm256_mul_epu32(q, m64));
    return cond_sub_once(r, m64);
}

/* 8 lanes -> 4 even and 4 odd lanes as reduced uint64 */
static inline void split_reduce(__m256i v, __m256i mu_lo, __m256i mu_hi, __m256i m64,
                                __m256i* e, __m256i* o)
{
    const __m256i lo32 = _mm256_set1_epi64x(0xFFFFFFFF);
    *e = reduce_exact(_mm256_and_si256(v, lo32), mu_lo, mu_hi, m64);
    *o = reduce_exact(_mm256_srli_epi64(v, 32), mu_lo, mu_hi, m64);
}

/* even/odd uint64 halves (each < 2^32) -> 8 lanes */
static inline __m256i recombine_eo(__m256i e, __m256i o)
{
    return _mm256_or_si256(e, _mm256_slli_epi64(o, 32));
}

/* scalar reference, same formulas as vecOpKernelGo */
static inline uint32_t s_add(uint32_t a, uint32_t b, uint32_t m)
{
    return m ? (uint32_t)(((uint64_t)a + b) % m) : (uint32_t)(a + b);
}
static inline uint32_t s_sub(uint32_t a, uint32_t b, uint32_t m)
{
    return m ? (uint32_t)(((uint64_t)(a % m) + m - (b % m)) % m) : (uint32_t)(a - b);
}
static inline uint32_t s_mul(uint32_t a, uint32_t b, uint32_t m)
{
    return m ? (uint32_t)(((uint64_t)a * b) % m) : (uint32_t)((uint64_t)a * b);
}

/* ---------------------------------------------------------------------
 * Gather: requires N power of two and bit < log2(N)
 * ------------------------------------------------------------------- */
static void fast_gather(uint32_t* restrict A, uint32_t* restrict B,
                        const uint32_t* restrict in, size_t N, uint32_t bit)
{
    size_t total = 2 * N;

    if (bit >= 3) {
        size_t block = (size_t)1 << bit;          /* block <= N/2, 2*block | 2N */
        size_t ai = 0;
        for (size_t i = 0; i < total; i += 2 * block, ai += block) {
            memcpy(A + ai, in + i,         block * sizeof(uint32_t));
            memcpy(B + ai, in + i + block, block * sizeof(uint32_t));
        }
        return;
    }

    __m256i perm = (bit == 0) ? _mm256_setr_epi32(0, 2, 4, 6, 1, 3, 5, 7)
                              : _mm256_setr_epi32(0, 1, 4, 5, 2, 3, 6, 7);
    size_t ai = 0, bi = 0, j = 0;
    for (; j + 8 <= total; j += 8, ai += 4, bi += 4) {
        __m256i v = _mm256_loadu_si256((const __m256i*)(in + j));
        if (bit != 2)
            v = _mm256_permutevar8x32_epi32(v, perm);
        _mm_storeu_si128((__m128i*)(A + ai), _mm256_castsi256_si128(v));
        _mm_storeu_si128((__m128i*)(B + bi), _mm256_extracti128_si256(v, 1));
    }
    for (; j < total; j++) {                    /* only N = 2, bit = 0 */
        if (((j >> bit) & 1) == 0) A[ai++] = in[j];
        else                       B[bi++] = in[j];
    }
}

/* ---------------------------------------------------------------------
 * ADD / SUB / MUL
 * ------------------------------------------------------------------- */
static void kernel_arith(const uint32_t* A, const uint32_t* B, uint32_t* C,
                         size_t N, vecop_t op, uint32_t m)
{
    size_t j = 0;
    if (m == 1) {
        memset(C, 0, N * sizeof(uint32_t));
        return;
    }
    if (m == 0) {
        for (; j + 8 <= N; j += 8) {
            __m256i va = _mm256_loadu_si256((const __m256i*)(A + j));
            __m256i vb = _mm256_loadu_si256((const __m256i*)(B + j));
            __m256i vc = (op == OP_ADD) ? _mm256_add_epi32(va, vb)
                       : (op == OP_SUB) ? _mm256_sub_epi32(va, vb)
                                        : _mm256_mullo_epi32(va, vb);
            _mm256_storeu_si256((__m256i*)(C + j), vc);
        }
    } else {
        uint64_t mu = barrett_mu(m);
        __m256i mu_lo = _mm256_set1_epi64x((int64_t)(mu & 0xFFFFFFFFu));
        __m256i mu_hi = _mm256_set1_epi64x((int64_t)(mu >> 32));
        __m256i m64   = _mm256_set1_epi64x((int64_t)m);
        for (; j + 8 <= N; j += 8) {
            __m256i ae, ao, be, bo, re, ro;
            split_reduce(_mm256_loadu_si256((const __m256i*)(A + j)), mu_lo, mu_hi, m64, &ae, &ao);
            split_reduce(_mm256_loadu_si256((const __m256i*)(B + j)), mu_lo, mu_hi, m64, &be, &bo);
            if (op == OP_ADD) {
                re = cond_sub_once(_mm256_add_epi64(ae, be), m64);
                ro = cond_sub_once(_mm256_add_epi64(ao, bo), m64);
            } else if (op == OP_SUB) {
                re = cond_sub_once(_mm256_sub_epi64(_mm256_add_epi64(ae, m64), be), m64);
                ro = cond_sub_once(_mm256_sub_epi64(_mm256_add_epi64(ao, m64), bo), m64);
            } else {
                re = reduce_exact(_mm256_mul_epu32(ae, be), mu_lo, mu_hi, m64);
                ro = reduce_exact(_mm256_mul_epu32(ao, bo), mu_lo, mu_hi, m64);
            }
            _mm256_storeu_si256((__m256i*)(C + j), recombine_eo(re, ro));
        }
    }
    for (; j < N; j++)
        C[j] = (op == OP_ADD) ? s_add(A[j], B[j], m)
             : (op == OP_SUB) ? s_sub(A[j], B[j], m)
                              : s_mul(A[j], B[j], m);
}

/* ---------------------------------------------------------------------
 * DOT: C[0] = sum A[j] B[j] (mod m, or mod 2^32 when m = 0)
 * ------------------------------------------------------------------- */
static uint32_t kernel_dot(const uint32_t* A, const uint32_t* B, size_t N, uint32_t m)
{
    size_t j = 0;
    if (m == 1)
        return 0;
    if (m == 0) {
        __m256i acc = _mm256_setzero_si256();
        for (; j + 8 <= N; j += 8)
            acc = _mm256_add_epi32(acc, _mm256_mullo_epi32(
                    _mm256_loadu_si256((const __m256i*)(A + j)),
                    _mm256_loadu_si256((const __m256i*)(B + j))));
        uint32_t t[8], s = 0;
        _mm256_storeu_si256((__m256i*)t, acc);
        for (int k = 0; k < 8; k++) s += t[k];
        for (; j < N; j++) s += A[j] * B[j];
        return s;
    }
    uint64_t mu = barrett_mu(m);
    __m256i mu_lo = _mm256_set1_epi64x((int64_t)(mu & 0xFFFFFFFFu));
    __m256i mu_hi = _mm256_set1_epi64x((int64_t)(mu >> 32));
    __m256i m64   = _mm256_set1_epi64x((int64_t)m);
    __m256i acc   = _mm256_setzero_si256();      /* < (N/8) * 2^33 <= 2^46 per lane */
    for (; j + 8 <= N; j += 8) {
        __m256i ae, ao, be, bo;
        split_reduce(_mm256_loadu_si256((const __m256i*)(A + j)), mu_lo, mu_hi, m64, &ae, &ao);
        split_reduce(_mm256_loadu_si256((const __m256i*)(B + j)), mu_lo, mu_hi, m64, &be, &bo);
        acc = _mm256_add_epi64(acc, reduce_exact(_mm256_mul_epu32(ae, be), mu_lo, mu_hi, m64));
        acc = _mm256_add_epi64(acc, reduce_exact(_mm256_mul_epu32(ao, bo), mu_lo, mu_hi, m64));
    }
    uint64_t t[4];
    _mm256_storeu_si256((__m256i*)t, acc);
    uint64_t s = (t[0] % m + t[1] % m + t[2] % m + t[3] % m) % m;
    for (; j < N; j++)
        s = (s + (uint64_t)A[j] * B[j] % m) % m;
    return (uint32_t)s;
}

/* ---------------------------------------------------------------------
 * STACK(K, block): C[j] = A[(j/block % K) * (N/K) + (j/(K*block)) * block + j % block]
 * ------------------------------------------------------------------- */
static void kernel_stack(const uint32_t* A, uint32_t* out, size_t N, uint32_t param)
{
    size_t K = param & 0xFFFF;
    size_t block = param >> 16;
    if (K < 2 || block < 1 || N % (K * block) != 0) { K = 2; block = 1; }

    if (K == 2 && (block & (block - 1)) == 0 && N >= 2) {
        size_t half = N / 2;
        size_t G = half / block;
        if (block == 1) {
            size_t i = 0;
            for (; i + 8 <= half; i += 8) {
                __m256i lo = _mm256_loadu_si256((const __m256i*)(A + i));
                __m256i hi = _mm256_loadu_si256((const __m256i*)(A + half + i));
                __m256i a = _mm256_unpacklo_epi32(lo, hi);
                __m256i b = _mm256_unpackhi_epi32(lo, hi);
                _mm256_storeu_si256((__m256i*)(out + 2 * i),     _mm256_permute2x128_si256(a, b, 0x20));
                _mm256_storeu_si256((__m256i*)(out + 2 * i + 8), _mm256_permute2x128_si256(a, b, 0x31));
            }
            for (; i < half; i++) {
                out[2 * i]     = A[i];
                out[2 * i + 1] = A[half + i];
            }
        } else if (block == half) {
            memcpy(out, A, N * sizeof(uint32_t));
        } else {
            size_t bytes = block * sizeof(uint32_t);
            for (size_t g = 0; g < G; g++) {
                memcpy(out + g * 2 * block,         A + g * block,        bytes);
                memcpy(out + g * 2 * block + block, A + half + g * block, bytes);
            }
        }
        return;
    }
    size_t part = N / K;
    for (size_t j = 0; j < N; j++)
        out[j] = A[((j / block) % K) * part + (j / (K * block)) * block + (j % block)];
}

/* ---------------------------------------------------------------------
 * Single pass on big-endian lanes (vecop_run_be)
 * ------------------------------------------------------------------- */

static inline __m256i bswap32x8(__m256i v)
{
    const __m256i s = _mm256_setr_epi8(3, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12,
                                       3, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12);
    return _mm256_shuffle_epi8(v, s);
}

static inline uint32_t ld_be(const uint8_t* p)
{
    uint32_t x;
    memcpy(&x, p, 4);
    return __builtin_bswap32(x);
}

static inline void st_be(uint8_t* p, uint32_t x)
{
    x = __builtin_bswap32(x);
    memcpy(p, &x, 4);
}

/* raw 4-byte lane move (no byte swap) */
static inline void mv_lane(uint8_t* out, size_t j, const uint8_t* L, size_t p)
{
    memcpy(out + 4 * j, L + 4 * p, 4);
}

static inline size_t pos_a(size_t j, uint32_t ib)
{
    return ((j >> ib) << (ib + 1)) | (j & (((size_t)1 << ib) - 1));
}

/* A[j..j+7], B[j..j+7] as native lanes, j multiple of 8, N >= 8 */
static inline void load_ab8(const uint8_t* L, size_t j, uint32_t ib, __m256i* A, __m256i* B)
{
    if (ib >= 3) {                                   /* j..j+7 inside one block */
        size_t blk = (size_t)1 << ib;
        size_t p = pos_a(j, ib);
        *A = bswap32x8(_mm256_loadu_si256((const __m256i*)(L + 4 * p)));
        *B = bswap32x8(_mm256_loadu_si256((const __m256i*)(L + 4 * (p + blk))));
        return;
    }
    __m256i v1 = bswap32x8(_mm256_loadu_si256((const __m256i*)(L + 8 * j)));
    __m256i v2 = bswap32x8(_mm256_loadu_si256((const __m256i*)(L + 8 * j + 32)));
    if (ib < 2) {                                    /* regroup to (A0..A3 | B0..B3) */
        __m256i idx = (ib == 0) ? _mm256_setr_epi32(0, 2, 4, 6, 1, 3, 5, 7)
                                : _mm256_setr_epi32(0, 1, 4, 5, 2, 3, 6, 7);
        v1 = _mm256_permutevar8x32_epi32(v1, idx);
        v2 = _mm256_permutevar8x32_epi32(v2, idx);
    }
    *A = _mm256_permute2x128_si256(v1, v2, 0x20);
    *B = _mm256_permute2x128_si256(v1, v2, 0x31);
}

/*
 * ADD/SUB/MUL on raw lanes with one reduce_exact per result (two for MUL),
 * each argument below 2^32 * m:
 *   ADD  a + b            <= 2^33 - 2
 *   SUB  a + M - b,  M = m * ceil(2^32 / m) in [2^32, 2^32 + m), M = 0 mod m
 *   MUL  red(a) * b       <  m * 2^32
 */
static uint64_t sub_bias(uint32_t m)
{
    uint64_t q = ((uint64_t)1 << 32) / m + (((uint64_t)1 << 32) % m != 0);
    return q * m;
}

static void be_arith(const uint8_t* L, uint8_t* out, size_t N, uint32_t ib, vecop_t op, uint32_t m)
{
    if (m == 1) {
        memset(out, 0, 4 * N);
        return;
    }
    size_t j = 0;
    if (N >= 8) {
        const __m256i lo32 = _mm256_set1_epi64x(0xFFFFFFFF);
        uint64_t mu = (m >= 2) ? barrett_mu(m) : 0;
        __m256i mu_lo = _mm256_set1_epi64x((int64_t)(mu & 0xFFFFFFFFu));
        __m256i mu_hi = _mm256_set1_epi64x((int64_t)(mu >> 32));
        __m256i m64   = _mm256_set1_epi64x((int64_t)m);
        __m256i bias  = _mm256_set1_epi64x((int64_t)((m >= 2) ? sub_bias(m) : 0));
        for (; j < N; j += 8) {
            __m256i A, B, C;
            load_ab8(L, j, ib, &A, &B);
            if (m == 0) {
                C = (op == OP_ADD) ? _mm256_add_epi32(A, B)
                  : (op == OP_SUB) ? _mm256_sub_epi32(A, B)
                                   : _mm256_mullo_epi32(A, B);
            } else {
                __m256i ae = _mm256_and_si256(A, lo32), ao = _mm256_srli_epi64(A, 32);
                __m256i be = _mm256_and_si256(B, lo32), bo = _mm256_srli_epi64(B, 32);
                __m256i xe, xo;
                if (op == OP_ADD) {
                    xe = _mm256_add_epi64(ae, be);
                    xo = _mm256_add_epi64(ao, bo);
                } else if (op == OP_SUB) {
                    xe = _mm256_sub_epi64(_mm256_add_epi64(ae, bias), be);
                    xo = _mm256_sub_epi64(_mm256_add_epi64(ao, bias), bo);
                } else {
                    xe = _mm256_mul_epu32(reduce_exact(ae, mu_lo, mu_hi, m64), be);
                    xo = _mm256_mul_epu32(reduce_exact(ao, mu_lo, mu_hi, m64), bo);
                }
                C = recombine_eo(reduce_exact(xe, mu_lo, mu_hi, m64), reduce_exact(xo, mu_lo, mu_hi, m64));
            }
            _mm256_storeu_si256((__m256i*)(out + 4 * j), bswap32x8(C));
        }
        return;
    }
    size_t blk = (size_t)1 << ib;
    for (; j < N; j++) {                             /* N = 1, 2, 4 */
        size_t p = pos_a(j, ib);
        uint32_t a = ld_be(L + 4 * p), b = ld_be(L + 4 * (p + blk));
        st_be(out + 4 * j, (op == OP_ADD) ? s_add(a, b, m) : (op == OP_SUB) ? s_sub(a, b, m) : s_mul(a, b, m));
    }
}

static void be_dot(const uint8_t* L, uint8_t* out, size_t N, uint32_t ib, uint32_t m)
{
    uint32_t r = 0;
    size_t j = 0;
    if (m == 1) {
        r = 0;
    } else if (N >= 8) {
        __m256i A, B;
        if (m == 0) {
            __m256i acc = _mm256_setzero_si256();
            for (; j < N; j += 8) {
                load_ab8(L, j, ib, &A, &B);
                acc = _mm256_add_epi32(acc, _mm256_mullo_epi32(A, B));
            }
            uint32_t t[8];
            _mm256_storeu_si256((__m256i*)t, acc);
            for (int k = 0; k < 8; k++) r += t[k];
        } else {
            uint64_t mu = barrett_mu(m);
            __m256i mu_lo = _mm256_set1_epi64x((int64_t)(mu & 0xFFFFFFFFu));
            __m256i mu_hi = _mm256_set1_epi64x((int64_t)(mu >> 32));
            __m256i m64   = _mm256_set1_epi64x((int64_t)m);
            __m256i acc   = _mm256_setzero_si256();   /* < (N/8) * 2^33 <= 2^46 */
            for (; j < N; j += 8) {
                const __m256i lo32 = _mm256_set1_epi64x(0xFFFFFFFF);
                load_ab8(L, j, ib, &A, &B);
                __m256i ae = reduce_exact(_mm256_and_si256(A, lo32), mu_lo, mu_hi, m64);
                __m256i ao = reduce_exact(_mm256_srli_epi64(A, 32), mu_lo, mu_hi, m64);
                acc = _mm256_add_epi64(acc, reduce_exact(_mm256_mul_epu32(ae, _mm256_and_si256(B, lo32)), mu_lo, mu_hi, m64));
                acc = _mm256_add_epi64(acc, reduce_exact(_mm256_mul_epu32(ao, _mm256_srli_epi64(B, 32)), mu_lo, mu_hi, m64));
            }
            uint64_t t[4];
            _mm256_storeu_si256((__m256i*)t, acc);
            r = (uint32_t)((t[0] % m + t[1] % m + t[2] % m + t[3] % m) % m);
        }
    } else {
        size_t blk = (size_t)1 << ib;
        uint64_t s = 0;
        for (; j < N; j++) {
            size_t p = pos_a(j, ib);
            uint64_t prod = (uint64_t)ld_be(L + 4 * p) * ld_be(L + 4 * (p + blk));
            s = m ? (s + prod % m) % m : (s + prod);
        }
        r = (uint32_t)s;
    }
    memset(out, 0, 4 * N);
    st_be(out, r);
}

static void be_move(const uint8_t* L, uint8_t* out, size_t N, uint32_t logN, uint32_t ib,
                    vecop_t op, uint32_t mod, const uint8_t* mask)
{
    size_t blk = (size_t)1 << ib;
    switch (op) {
    case OP_PERMUTE:
        for (size_t j = 0; j < N; j++) {
            uint32_t idx = ld_be(L + 4 * pos_a(j, ib));
            if (idx < N) mv_lane(out, j, L, pos_a(idx, ib) + blk);
            else         memset(out + 4 * j, 0, 4);
        }
        break;
    case OP_WHERE:
        for (size_t j = 0; j < N; j++) {
            size_t p = pos_a(j, ib);
            if ((mask[(j & 255) >> 3] >> (7 - (j & 7))) & 1) p += blk;
            mv_lane(out, j, L, p);
        }
        break;
    case OP_REPEAT: {
        size_t K = mod;
        if (K < 1 || K > N) K = N;
        for (size_t j = 0; j < N; j++)
            mv_lane(out, j, L, pos_a((j * K) >> logN, ib));
        break;
    }
    case OP_RESHAPE: {
        size_t K = mod;
        if (K < 2 || K > N || N % K != 0) K = N;
        uint32_t lk = (uint32_t)__builtin_ctzll((unsigned long long)K);
        uint32_t lc = logN - lk;
        for (size_t j = 0; j < N; j++)
            mv_lane(out, j, L, pos_a(((j & (K - 1)) << lc) | (j >> lk), ib));
        break;
    }
    case OP_STACK: {
        size_t K = mod & 0xFFFF, block = mod >> 16;
        if (K < 2 || block < 1 || N % (K * block) != 0) { K = 2; block = 1; }
        if (N < K * block) {                         /* N = 1: C[0] = A[0] */
            mv_lane(out, 0, L, pos_a(0, ib));
            break;
        }
        uint32_t lb = (uint32_t)__builtin_ctzll((unsigned long long)block);
        uint32_t lk = (uint32_t)__builtin_ctzll((unsigned long long)K);
        uint32_t lp = logN - lk;
        for (size_t j = 0; j < N; j++)
            mv_lane(out, j, L, pos_a((((j >> lb) & (K - 1)) << lp) | ((j >> (lb + lk)) << lb) | (j & (block - 1)), ib));
        break;
    }
    default:
        break;
    }
}

/*
 * vecop_run_be: lanes = 2N big-endian uint32 (8N bytes), out = 4N bytes, all
 * written. mask = 32 bytes for WHERE (NULL otherwise). Same shape rules and
 * results as vecop_simple / vecOpKernelGo. out must not overlap lanes.
 */
int vecop_run_be(const uint8_t* lanes, uint8_t* out, size_t N, uint32_t inIndexBit,
                 vecop_t op, uint32_t modulus, const uint8_t* mask)
{
    if (N == 0 || N > VECOP_MAX_N || (N & (N - 1)) != 0)
        return VECOP_ERR_SHAPE;
    uint32_t logN = (uint32_t)__builtin_ctzll((unsigned long long)N);
    if (inIndexBit > logN)
        return VECOP_ERR_INBIT;
    if ((int)op < OP_ADD || op > OP_STACK || (op == OP_WHERE && mask == NULL))
        return VECOP_ERR_OP;
    switch (op) {
    case OP_ADD: case OP_SUB: case OP_MUL:
        be_arith(lanes, out, N, inIndexBit, op, modulus);
        break;
    case OP_DOT:
        be_dot(lanes, out, N, inIndexBit, modulus);
        break;
    default:
        be_move(lanes, out, N, logN, inIndexBit, op, modulus, mask);
        break;
    }
    return VECOP_OK;
}

/* ---------------------------------------------------------------------
 * Entry point
 * ------------------------------------------------------------------- */
int vecop_simple(const uint32_t* in, uint32_t* out, size_t N,
                 uint32_t inIndexBit, vecop_t op, uint32_t modulus)
{
    if (N == 0 || N > VECOP_MAX_N || (N & (N - 1)) != 0)
        return VECOP_ERR_SHAPE;
    uint32_t logN = (uint32_t)__builtin_ctzll((unsigned long long)N);
    if (inIndexBit > logN)
        return VECOP_ERR_INBIT;
    if ((int)op < OP_ADD || op > OP_STACK || op == OP_WHERE)
        return VECOP_ERR_OP;

    const uint32_t *A, *B;
    uint32_t A_s[STACK_LANES] __attribute__((aligned(32)));
    uint32_t B_s[STACK_LANES] __attribute__((aligned(32)));
    uint32_t *A_h = NULL, *B_h = NULL;

    if (inIndexBit == logN) {                    /* A = in[0..N), B = in[N..2N) */
        A = in;
        B = in + N;
    } else {
        uint32_t *a = A_s, *b = B_s;
        if (N > STACK_LANES) {
            A_h = (uint32_t*)aligned_alloc(32, N * sizeof(uint32_t));
            B_h = (uint32_t*)aligned_alloc(32, N * sizeof(uint32_t));
            if (!A_h || !B_h) { free(A_h); free(B_h); return VECOP_ERR_ALLOC; }
            a = A_h; b = B_h;
        }
        fast_gather(a, b, in, N, inIndexBit);
        A = a;
        B = b;
    }

    switch (op) {
    case OP_ADD: case OP_SUB: case OP_MUL:
        kernel_arith(A, B, out, N, op, modulus);
        break;
    case OP_DOT:
        memset(out, 0, N * sizeof(uint32_t));
        out[0] = kernel_dot(A, B, N, modulus);
        break;
    case OP_PERMUTE:
        for (size_t j = 0; j < N; j++)
            out[j] = (A[j] < N) ? B[A[j]] : 0;
        break;
    case OP_REPEAT: {
        size_t K = modulus;
        if (K < 1 || K > N) K = N;
        for (size_t j = 0; j < N; j++)
            out[j] = A[(j * K) / N];
        break;
    }
    case OP_RESHAPE: {
        size_t K = modulus;
        if (K < 2 || K > N || N % K != 0) K = N;
        size_t cols = N / K;
        for (size_t j = 0; j < N; j++)
            out[j] = A[(j % K) * cols + (j / K)];
        break;
    }
    case OP_STACK:
        kernel_stack(A, out, N, modulus);
        break;
    default:
        break;
    }

    free(A_h);
    free(B_h);
    return VECOP_OK;
}
