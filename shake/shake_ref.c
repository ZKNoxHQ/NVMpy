/* shake_ref.c — Portable reference implementation of SHAKE-128/256
 *
 * Implements Keccak-f[1600] permutation and SHAKE XOF.
 * No platform-specific intrinsics. Compiles on any C99 target.
 */

#include "shake_precompile.h"
#include <string.h>

/* ═══════════════════════════════════════════════════════════════════
 *  Keccak-f[1600] constants
 * ═══════════════════════════════════════════════════════════════════ */

static const uint64_t RC[24] = {
    0x0000000000000001ULL, 0x0000000000008082ULL,
    0x800000000000808aULL, 0x8000000080008000ULL,
    0x000000000000808bULL, 0x0000000080000001ULL,
    0x8000000080008081ULL, 0x8000000000008009ULL,
    0x000000000000008aULL, 0x0000000000000088ULL,
    0x0000000080008009ULL, 0x000000008000000aULL,
    0x000000008000808bULL, 0x800000000000008bULL,
    0x8000000000008089ULL, 0x8000000000008003ULL,
    0x8000000000008002ULL, 0x8000000000000080ULL,
    0x000000000000800aULL, 0x800000008000000aULL,
    0x8000000080008081ULL, 0x8000000000008080ULL,
    0x0000000080000001ULL, 0x8000000080008008ULL,
};

static const int ROTC[24] = {
     1,  3,  6, 10, 15, 21, 28, 36,
    45, 55,  2, 14, 27, 41, 56,  8,
    25, 43, 62, 18, 39, 61, 20, 44,
};

static const int PILN[24] = {
    10,  7, 11, 17, 18,  3,  5, 16,
     8, 21, 24,  4, 15, 23, 19, 13,
    12,  2, 20, 14, 22,  9,  6,  1,
};

static inline uint64_t rotl64(uint64_t x, int n) {
    return (x << n) | (x >> (64 - n));
}

/* ═══════════════════════════════════════════════════════════════════
 *  Keccak-f[1600] — reference (scalar)
 * ═══════════════════════════════════════════════════════════════════ */

void keccakf1600_ref(uint64_t st[25]) {
    uint64_t t, bc[5];

    for (int round = 0; round < 24; round++) {
        /* θ (theta) */
        for (int i = 0; i < 5; i++)
            bc[i] = st[i] ^ st[i + 5] ^ st[i + 10] ^ st[i + 15] ^ st[i + 20];
        for (int i = 0; i < 5; i++) {
            t = bc[(i + 4) % 5] ^ rotl64(bc[(i + 1) % 5], 1);
            for (int j = 0; j < 25; j += 5)
                st[j + i] ^= t;
        }

        /* ρ (rho) + π (pi) */
        t = st[1];
        for (int i = 0; i < 24; i++) {
            int j = PILN[i];
            bc[0] = st[j];
            st[j] = rotl64(t, ROTC[i]);
            t = bc[0];
        }

        /* χ (chi) */
        for (int j = 0; j < 25; j += 5) {
            for (int i = 0; i < 5; i++)
                bc[i] = st[j + i];
            for (int i = 0; i < 5; i++)
                st[j + i] ^= (~bc[(i + 1) % 5]) & bc[(i + 2) % 5];
        }

        /* ι (iota) */
        st[0] ^= RC[round];
    }
}

/* ═══════════════════════════════════════════════════════════════════
 *  SHAKE XOF — sponge construction
 * ═══════════════════════════════════════════════════════════════════ */

static void shake_impl(
    const uint8_t *input, size_t input_len,
    uint8_t *output, size_t output_len,
    int mode,
    void (*permute)(uint64_t[25]))
{
    /* Rate in bytes: SHAKE-128 = 168, SHAKE-256 = 136 */
    size_t rate = (mode == 128) ? 168 : 136;
    uint64_t state[25];
    memset(state, 0, sizeof(state));
    uint8_t *st_bytes = (uint8_t *)state;

    /* ── Absorb phase ───────────────────────────────────── */
    size_t off = 0;
    while (off + rate <= input_len) {
        for (size_t i = 0; i < rate; i++)
            st_bytes[i] ^= input[off + i];
        permute(state);
        off += rate;
    }
    /* Absorb remaining bytes */
    size_t rem = input_len - off;
    for (size_t i = 0; i < rem; i++)
        st_bytes[i] ^= input[off + i];

    /* SHAKE domain separation: 0x1F, then pad10*1 */
    st_bytes[rem] ^= 0x1F;
    st_bytes[rate - 1] ^= 0x80;
    permute(state);

    /* ── Squeeze phase ──────────────────────────────────── */
    size_t out_off = 0;
    while (out_off < output_len) {
        size_t chunk = output_len - out_off;
        if (chunk > rate) chunk = rate;
        memcpy(output + out_off, st_bytes, chunk);
        out_off += chunk;
        if (out_off < output_len)
            permute(state);
    }
}

void shake_ref(
    const uint8_t *input, size_t input_len,
    uint8_t *output, size_t output_len,
    int mode)
{
    shake_impl(input, input_len, output, output_len, mode, keccakf1600_ref);
}

/* ═══════════════════════════════════════════════════════════════════
 *  Precompile entry — reference
 * ═══════════════════════════════════════════════════════════════════ */

static uint64_t read_be_u64(const uint8_t *p) {
    return ((uint64_t)p[0] << 56) | ((uint64_t)p[1] << 48) |
           ((uint64_t)p[2] << 40) | ((uint64_t)p[3] << 32) |
           ((uint64_t)p[4] << 24) | ((uint64_t)p[5] << 16) |
           ((uint64_t)p[6] <<  8) | ((uint64_t)p[7]);
}

int shake_precompile_ref(
    const uint8_t *input, size_t input_len,
    uint8_t *output, size_t *output_len)
{
    if (input_len < 64) return -1;

    /* Parse header (big-endian uint256, read last 8 bytes) */
    uint64_t mode   = read_be_u64(input + 24);
    uint64_t outLen = read_be_u64(input + 56);

    if (mode != 128 && mode != 256) return -1;
    if (outLen == 0 || outLen > 65536) return -1;

    const uint8_t *data = input + 64;
    size_t data_len = input_len - 64;

    shake_ref(data, data_len, output, (size_t)outLen, (int)mode);
    *output_len = (size_t)outLen;
    return 0;
}
