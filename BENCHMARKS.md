# NVMpy Benchmarks

**CPU**: 13th Gen Intel Core i7-1370P  
**Reference**: ecrecover = 46,741 ns = 3000 gas → **1 gas ≈ 15.58 ns**  
**Date**: March 2026  
**Spec**: 9 ops, 128B header, N output, `vecop_simple()` kernel

## NTT Gas Results (Falcon-512, calibrated)

| Implementation | Forward | Inverse | Roundtrip | vs Pure Yul |
|---|---|---|---|---|
| Pure Yul (reference) | 427,040 | 463,695 | 890,735 | 1.0× |
| **Precompile (0x20)** | **19,250** | **20,004** | **39,254** | **22.7×** |
| **Opcode (0x4c)** | **7,104** | **6,816** | **13,920** | **64.0×** |

### NTT call breakdown (precompile, per layer)

| Call | Input | Output | Gas (calibrated, N=512) |
|---|---|---|---|
| REPEAT | 4224 | 2048 | ~60 |
| MUL | 4224 | 2048 | ~60 |
| ADD | 2176 | 1024 | ~40 |
| SUB | 2176 | 1024 | ~40 |
| STACK | 4224 | 2048 | ~60 |
| **Layer total** | | | **~260 kernel + ~500 warm call** |
| **9 layers** | | | **~6,840 kernel + ~4,500 calls** |
| **+ overhead** | | | **~19,250 total** |

Overhead includes: header mstore (~1,600), mcopy data→MUL (~1,750), mcopy twiddles (~1,560), memory expansion (~3,000).

### NTT optimization history

| Version | Forward | Inverse | Key change |
|---|---|---|---|
| Pure Yul | 427,040 | 463,695 | No precompile |
| Split-buffer | 221,878 | 229,270 | Separate even/odd buffers |
| WHERE merge | 147,453 | ~160,000 | WHERE op replaces mstore loops |
| Packed I/O + REPEAT | 71,100 | 82,587 | REPEAT op, packed uint32 |
| Zero-copy + inline | 54,671 | 62,607 | No buffer copies, inline zetas |
| Calibrated gas | 24,903 | 26,254 | AVX2-anchored gas costs |
| mcopy + unified constants | 19,275 | 20,691 | mcopy/datacopy, single TWIDDLES |
| **STACK merge** | **19,250** | **20,004** | STACK op replaces Yul bit-shuffling |
| **Opcode + STACK** | **7,104** | **6,816** | 7-item stack, vecop_simple, STACK merge |

## Operation Flags

| Op | Flag | Hex | Code | Description |
|---|---|---|---|---|
| ADD | `+` | 0x2B | 0 | Modular addition |
| SUB | `-` | 0x2D | 1 | Modular subtraction |
| MUL | `*` | 0x2A | 2 | Modular multiplication (Barrett) |
| DOT | `.` | 0x2E | 3 | Dot product |
| PERMUTE | `P` | 0x50 | 4 | Index-based lookup |
| WHERE | `W` | 0x57 | 5 | Mask-based mux |
| REPEAT | `R` | 0x52 | 6 | Element stretch |
| RESHAPE | `H` | 0x48 | 7 | 2D transpose |
| STACK | `T` | 0x54 | 8 | Block interleave |

## C/AVX2 Kernel — ns/op (calibrated gas)

Direct call to `vecop_simple()` via CGO. Barrett reduction, 8 lanes/cycle.

| Op | N=4 | N=8 | N=16 | N=32 | N=64 | N=128 | N=256 | N=512 | N=1024 |
|---|---|---|---|---|---|---|---|---|---|
| ADD | 382 (25) | 389 (25) | 396 (25) | 424 (27) | 483 (31) | 556 (36) | 736 (47) | 1070 (69) | 1845 (118) |
| SUB | 378 (24) | 385 (25) | 401 (26) | 427 (27) | 468 (30) | 560 (36) | 745 (48) | 1109 (71) | 1856 (119) |
| MUL | 378 (24) | 387 (25) | 399 (26) | 433 (28) | 521 (33) | 556 (36) | 723 (46) | 1082 (69) | 1793 (115) |
| DOT | 140 (9) | 138 (9) | 143 (9) | 148 (10) | 157 (10) | 204 (13) | 268 (17) | 383 (25) | 964 (62) |
| PERMUTE | 132 (8) | 133 (9) | 138 (9) | 148 (9) | 191 (12) | 282 (18) | 405 (26) | 608 (39) | 1385 (89) |
| WHERE | 126 (8) | 132 (8) | 138 (9) | 167 (11) | 214 (14) | 314 (20) | 517 (33) | 881 (57) | 1960 (126) |
| REPEAT | 135 (9) | 156 (10) | 204 (13) | 295 (19) | 477 (31) | 880 (56) | 1630 (105) | 3124 (201) | 6397 (411) |
| RESHAPE | — | — | — | — | — | — | — | — | — |
| STACK | — | — | — | — | — | — | — | — | — |

RESHAPE and STACK benchmarks pending — run `make calibrate` to generate.

## Pure Go Kernel — ns/op (calibrated gas)

Direct call to `vecOpKernelGo()`. No parsing, no BE encode/decode.

| Op | N=4 | N=8 | N=16 | N=32 | N=64 | N=128 | N=256 | N=512 | N=1024 |
|---|---|---|---|---|---|---|---|---|---|
| ADD | 140 (9) | 189 (12) | 326 (21) | 607 (39) | 1210 (78) | 2367 (152) | 4600 (295) | 9115 (585) | 18085 (1161) |
| SUB | 141 (9) | 187 (12) | 330 (21) | 613 (39) | 1221 (78) | 2376 (152) | 4652 (299) | 9149 (587) | 18328 (1176) |
| MUL | 140 (9) | 193 (12) | 332 (21) | 609 (39) | 1201 (77) | 2324 (149) | 4574 (294) | 8899 (571) | 17952 (1152) |
| DOT | 146 (9) | 232 (15) | 418 (27) | 760 (49) | 1512 (97) | 2929 (188) | 5716 (367) | 11471 (736) | 23047 (1479) |
| PERMUTE | 134 (9) | 174 (11) | 279 (18) | 487 (31) | 950 (61) | 1828 (117) | 3522 (226) | 6864 (441) | 13418 (861) |
| WHERE | 145 (9) | 221 (14) | 428 (27) | 754 (48) | 1242 (80) | 1977 (127) | 3805 (244) | 7459 (479) | 17833 (1145) |
| REPEAT | 148 (9) | 197 (13) | 310 (20) | 641 (41) | 1430 (92) | 2492 (160) | 5996 (385) | 9738 (625) | 19507 (1252) |
| RESHAPE | — | — | — | — | — | — | — | — | — |
| STACK | — | — | — | — | — | — | — | — | — |

## Kernel Speedup: Go vs C/AVX2 at N=512

| Op | Go (ns) | C/AVX2 (ns) | Speedup |
|---|---|---|---|
| ADD | 9115 | 1070 | 8.5× |
| SUB | 9149 | 1109 | 8.2× |
| MUL | 8899 | 1082 | 8.2× |
| DOT | 11471 | 383 | 30.0× |
| PERMUTE | 6864 | 608 | 11.3× |
| WHERE | 7459 | 881 | 8.5× |
| REPEAT | 9738 | 3124 | 3.1× |

## Notes

- Format: `ns (calibrated gas)` where gas = ns × (3000 / ecrecover_ns)
- C/AVX2 has ~370 ns CGO call overhead (visible at small N where C ≈ Go)
- RESHAPE and STACK are scalar loops (no AVX2 yet) — expect similar cost to PERMUTE
- The precompile uses the Go kernel by default (pure Go build). The C/AVX2 kernel is used by the opcode path (CGO_ENABLED=1)
- Run `make calibrate` to regenerate the gas table from fresh benchmarks
- Run `make bench` for raw kernel timings
