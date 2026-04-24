/* shake_precompile.h — SHAKE-128/256 precompile for Ethereum
 *
 * Precompile ABI (address 0x21):
 *   Input:  [0..31]  mode     uint256 (128 or 256)
 *           [32..63] outLen   uint256 (desired output bytes)
 *           [64..]   data     raw input bytes
 *   Output: outLen bytes of SHAKE output
 *
 * Two implementations:
 *   shake_precompile_ref()  — portable C reference
 *   shake_precompile_avx2() — AVX2-accelerated Keccak-f[1600]
 */

#ifndef SHAKE_PRECOMPILE_H
#define SHAKE_PRECOMPILE_H

#include <stdint.h>
#include <stddef.h>

/* Keccak-f[1600] permutation — reference (portable) */
void keccakf1600_ref(uint64_t state[25]);

/* Keccak-f[1600] permutation — AVX2 accelerated */
void keccakf1600_avx2(uint64_t state[25]);

/* SHAKE XOF — reference implementation */
void shake_ref(
    const uint8_t *input, size_t input_len,
    uint8_t *output, size_t output_len,
    int mode  /* 128 or 256 */
);

/* SHAKE XOF — AVX2 implementation */
void shake_avx2(
    const uint8_t *input, size_t input_len,
    uint8_t *output, size_t output_len,
    int mode
);

/* Precompile entry points (parse ABI header, call SHAKE) */
int shake_precompile_ref(
    const uint8_t *input, size_t input_len,
    uint8_t *output, size_t *output_len
);

int shake_precompile_avx2(
    const uint8_t *input, size_t input_len,
    uint8_t *output, size_t *output_len
);

#endif /* SHAKE_PRECOMPILE_H */
