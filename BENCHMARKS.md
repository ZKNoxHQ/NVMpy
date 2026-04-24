# NVMpy Benchmarks

## Hardware

- **CPU**: Intel i7-1370P (13th Gen, AVX2)
- **Kernel**: C/AVX2 (Barrett reduction)
- **Calibration anchor**: ecrecover = 3000 gas ≈ 54,152 ns → 1 gas ≈ 18.05 ns

## Calibrated Gas Table (per op, per N)

| Op | N=4 | N=8 | N=16 | N=32 | N=64 | N=128 | N=256 | N=512 | N=1024 |
|---|---|---|---|---|---|---|---|---|---|
| ADD | 9 | 8 | 10 | 12 | 17 | 27 | 47 | 88 | 185 |
| SUB | 8 | 8 | 10 | 14 | 17 | 27 | 49 | 91 | 186 |
| MUL | 8 | 8 | 10 | 11 | 17 | 27 | 47 | 86 | 180 |
| DOT | 8 | 8 | 11 | 11 | 17 | 26 | 46 | 87 | 182 |
| PERMUTE | 7 | 8 | 9 | 10 | 13 | 19 | 31 | 58 | 117 |
| WHERE | 6 | 7 | 7 | 8 | 11 | 16 | 26 | 47 | 99 |
| REPEAT | 8 | 9 | 10 | 17 | 29 | 52 | 100 | 203 | 402 |
| RESHAPE | 8 | 9 | 11 | 17 | 29 | 54 | 101 | 198 | 395 |
| STACK | 8 | 8 | 9 | 10 | 13 | 18 | 32 | 60 | 119 |

STACK is benchmarked at worst-case block=2 (pair interleave). Actual NTT layers use block=1..256; all are faster than block=2.

## Falcon-512 NTT Gas Costs

| Implementation | Forward | Inverse | Roundtrip | vs Pure Yul |
|---|---|---|---|---|
| Pure Yul (reference) | 427,040 | 463,695 | 890,735 | 1.0× |
| Precompile v1 (0x20) | 19,786 | 20,541 | 40,327 | 22.1× |
| **Precompile v2 (0x20, OPT 1+2+3)** | **17,432** | **17,442** | **34,874** | **25.5×** |
| Opcode v1 (0x4c) | 7,640 | 7,353 | 14,993 | 59.4× |
| **Opcode v2 (0x4c, OPT 2 on inv)** | **7,640** | **6,955** | **14,595** | **61.0×** |

All v2 numbers are measured on-chain. OPT 1 is not applicable to the
opcode path (no header copy needed); OPT 3 was also reverted on the
forward opcode because the `switch` overhead in Yul outweighed the
single STACK call saved. See `OPTIMIZATIONS.md` for the full derivation.

### Savings: precompile → opcode

| | Forward | Inverse | Roundtrip |
|---|---|---|---|
| Gas saved | 12,146 | 13,188 | 25,334 |
| Reduction | -61% | -64% | -63% |

## NTT Gas Breakdown (precompile, forward, estimated)

Per layer: 5 precompile calls (REPEAT + MUL + ADD + SUB + STACK)

| Component | Gas/layer | Total (×9) | % |
|---|---|---|---|
| REPEAT (N=512) | 203 | 1,827 | 9% |
| MUL (N=512) | 86 | 774 | 4% |
| ADD (N=256) | 47 | 423 | 2% |
| SUB (N=256) | 49 | 441 | 2% |
| STACK (N=512) | 60 | 540 | 3% |
| warm staticcall (×5) | 500 | 4,500 | 23% |
| header mstore (×5) | ~75 | ~675 | 3% |
| mcopy data→MUL | ~195 | 1,755 | 9% |
| EVM loop overhead | ~100 | 900 | 5% |
| **Total** | | **~19,786** | |

The dominant cost is warm staticcall overhead (100 gas × 45 calls = 4,500 gas = 23%).

## Optimization History

| Version | Forward | Inverse | Key change |
|---|---|---|---|
| Pure Yul | 427,040 | 463,695 | No precompile |
| Split-buffer | 221,878 | 229,270 | Separate even/odd buffers |
| WHERE merge | 147,453 | ~160,000 | WHERE op replaces mstore loops |
| Packed I/O + REPEAT | 71,100 | 82,587 | REPEAT op, packed uint32 |
| Zero-copy + inline | 54,671 | 62,607 | No buffer copies, inline zetas |
| Calibrated gas | 24,903 | 26,254 | AVX2-anchored gas costs |
| mcopy + unified constants | 19,275 | 20,691 | mcopy/datacopy, single TWIDDLES |
| STACK merge | 19,250 | 20,004 | STACK op replaces Yul bit-shuffling |
| **AVX2 STACK + recalibrate** | **19,786** | **20,541** | AVX2 unpack/memcpy for STACK |
| **v2: OPT 1+2+3 (projected)** | **~17,916** | **~18,199** | Persistent data + fused n⁻¹ + skip s=8 STACK (conservative) |
| **Opcode + STACK** | **7,640** | **7,353** | 7-item stack, vecop_simple |
| **Opcode v2: OPT 2 on inv** | **7,640** | **6,955** | Fused n⁻¹ into s=8 twiddles (inverse only) |

## Cross-check

All three implementations produce identical keccak256 hashes on the test polynomial `a[i] = (i×37+5) % 12289`:

```
Forward: 0xc216d5689f2e39cde241924dd678cb46f1064d96958040e9ae729f98c043ca31
```

Verified across: Python reference, Solidity precompile, Yul opcode.
