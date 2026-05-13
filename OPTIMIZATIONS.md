# NVMpy Solidity Optimizations — v2 (conservative)

This document describes three algorithmic optimizations applied to
`FalconNTT_Fwd.sol` and `FalconNTT_Inv.sol`. The precompile itself is
untouched; these changes are purely in the caller-side Solidity glue.

All three optimizations are **verified equivalent** to the canonical
reference in `ntt_reference.py` on 20 random polynomials plus edge cases.
Run `python3 reference/ntt_optimized_check.py` to re-verify.

---

## Important lesson learned: header hoisting is memory-unsafe

An earlier draft of this patch attempted to hoist the STACK-op header
fields (`0x54`, `inIdxBit=9`) outside the per-layer loop. This was wrong
because those slots sit **inside regions that other precompile calls write
into**, so they get clobbered during execution:

- Forward: STACK header at `B+8192..B+8288` sits inside the MUL products
  region (`B+6240..B+8288`). MUL overwrites it every layer.
- Forward: ADD/SUB modulus at `B+6176` sits inside the REPEAT twiddle
  region (`B+4192..B+6240`). REPEAT overwrites it every layer.
- Inverse: STACK header at `B+4096..B+4192` sits **inside the persistent
  data region** itself. Hoisting it before the loop silently corrupted
  `data[60..63]` before the first ADD even ran.
- Inverse: MUL header at `B+6144..B+6240` sits inside the SUB diffs region
  (`B+5216..B+6240`). SUB overwrites it every layer.

The conservative version below writes these headers **inside the loop**
at the point where they are about to be used, right after any preceding
call that would have clobbered them. The only header slot that is actually
safe to hoist is the MUL header in the Forward contract (`B+2048..B+2144`)
and the ADD/SUB modulus in the Inverse contract (`B+2080`) — those regions
are never written by any precompile.

The extra mstores cost ~50 gas per forward NTT and ~160 gas per inverse
NTT. They are included in the estimates below.

---

## OPT 1 — Persistent data layout (eliminate per-layer mcopy)

### Before

```solidity
// 2. MUL: [data | twiddles] -> products
mcopy(add(B, 2144), B, 2048)                 // 2048-byte copy every layer
if iszero(staticcall(gas(), 0x20, add(B, 2048), 4192, add(B, 6240), 2048)) { revert(0,0) }
```

The `mcopy` duplicated the 512-element data vector from `B+0` to `B+2144`
so that MUL could read it as its A operand (immediately after the header).

### After

Data lives persistently at `B+2144` from packing through unpacking. MUL reads
it in place; STACK (or the final-layer write in the s=8 case) writes output
back to the same location.

```solidity
// 2. MUL: data already at B+2144
if iszero(staticcall(gas(), 0x20, add(B, 2048), 4192, add(B, 6240), 2048)) { revert(0,0) }
```

### Impact

- 9 × ~195 gas = **~1,755 gas saved per NTT call** (fwd and inv).
- `_pack` / `_unpack` call sites now pass `B + 2144` instead of `B`.
- Memory footprint: unchanged (14,720 bytes). The region `B+0..2048` is
  now unused but preserved to keep all downstream offsets stable.

---

## OPT 2 — Fuse n⁻¹ scaling into the s=8 inverse twiddles

### Observation

At the last layer (s=8), the compact inverse twiddles are `[1, INV_PSI_REV[1]] = [1, 10810]`.
The MUL at that layer computes `data × [1^256 | 10810^256]`. The post-loop
scaling then applies `× 12265` uniformly. By associativity of modular multiplication:

```
data_final[j] = data[j] × twiddle[j] × 12265
             = data[j] × (twiddle[j] × 12265 mod Q)
```

So we can pre-multiply the compact twiddles:

| Position | Original | Fused |
|---|---|---|
| 0 | 1 | 12265 × 1 = **12265** |
| 1 | 10810 | 12265 × 10810 mod 12289 = **10918** |

### After

At `s == 8`, the REPEAT mcopy source is hard-coded to the fused constants:

```solidity
// OPT 2: fused inv-twiddles = [12265, 10918]  (12265 × 10810 mod 12289 = 10918)
mstore(add(B, 10592), 0x00002fe900002aa6000000000000000000000000000000000000000000000000)
```

The entire post-loop scaling block is **removed**.

### Impact

- 1 REPEAT (203) + 1 MUL (86) + 1 mcopy 2048 (~195) + 2 warm staticcall (200) ≈ **~580 gas saved per inverse NTT**.
- No memory impact.
- **Arithmetic invariant**: `N_INV × INV_PSI_REV[1] mod Q == 10918` — see `ntt_optimized_check.py`.

---

## OPT 3 — Skip STACK at the boundary layer s=8

### Observation

STACK with `K=2, block=2^s` at `s=8` (so `block=256, K=2, N=512, N/K=256`)
reduces to the identity permutation `C[j] = A[j]` for all `j`.

### After

At the s=8 boundary layer, ADD and SUB outputs are written directly to the
two halves of the output buffer — exactly what identity STACK would produce.

**Forward (s=8 is the first layer):**

```solidity
// ADD  -> data[0..N/2]   (bytes B+2144..B+3168)
staticcall(..., add(B, 6144), 2144, add(B, 2144), 1024)
// SUB  -> data[N/2..N]   (bytes B+3168..B+4192)
staticcall(..., add(B, 6144), 2144, add(B, 3168), 1024)
```

**Inverse (s=8 is the last layer):**

```solidity
// ADD  -> merged[0..1024]       (bytes B+6240..B+7264)
staticcall(..., add(B, 2048), 2144, add(B, 6240), 1024)
// SUB  -> merged[1024..2048]    (bytes B+7264..B+8288)
staticcall(..., add(B, 2048), 2144, add(B, 7264), 1024)
```

No STACK staticcall, no STACK header writes at this layer.

### Impact

- 1 STACK (N=512) = 60 gas + 1 warm staticcall = 100 gas + 3 header mstores ≈ 9 gas
  = **~169 gas saved per NTT** (both fwd and inv).

---

## Cumulative impact (revised for conservative hoisting)

| NTT | Before | After | Δ | % |
|---|---|---|---|---|
| Forward  | 19,786 gas | **~17,916 gas** | −1,870 | −9.5% |
| Inverse  | 20,541 gas | **~18,199 gas** | −2,342 | −11.4% |
| **Roundtrip** | **40,327 gas** | **~36,115 gas** | **−4,212** | **−10.4%** |

These are ~200 gas/roundtrip worse than the earlier (incorrect) hoisted
draft, which is the price of correctness. To be confirmed by on-chain
measurement of `gasNttForward()` / `gasNttInverse()`.

---

## Non-applied optimizations (documented for future work)

### OPT 4 — Memory compaction

Current layout uses 14,720 bytes (460 words). By shifting data to `B+96`
and reclaiming the unused `B+0..2048` region, the layout compacts to
~10,500 bytes (~328 words). Memory-expansion savings: ~600 gas per call.
Not applied here to keep the diff minimal; requires adjusting every offset.

### OPT 5 — Skip identity MUL halves at every layer

Every layer wastes N/2 multiplications by 1 (the "1" half of the compact
twiddles `[1, ω_g]`). The extra WHERE+assembly overhead nearly cancels
the MUL savings, except possibly at s=8 where X and Y are already
contiguous halves (saving ~140 gas). Future work.

### OPT 7 — Unified `polyMul(a, b)` API

A single function that packs once, calls both forward NTTs, does pointwise
MUL via the precompile (N=512 = 86 gas vs. ~4,000 gas in Yul), then
inverse-NTTs and unpacks once. Estimated **~30K gas saved on `poly_mul`**
(~120K → ~88K). Requires a library redesign, not just tuning of the
existing NTT contracts.

---

## Verification

```bash
$ python3 reference/ntt_optimized_check.py

═══ NVMpy Optimized NTT — Cross-check vs reference ═══
  FUSED s=8 compact twiddles: [12265, 10918]    ✓
  Forward NTT match (20 seeds)... PASS
  Inverse NTT match (20 seeds)... PASS
  Optimized fwd+inv roundtrip (20 seeds)... PASS
  Edge cases (zero, all-one, max)... PASS
═══ All cross-checks PASS ═══
```

All three optimizations preserve semantics exactly.

---

## Portability to the opcode path (0x4c)

The same three optimizations were reviewed for the native VECOP opcode
in `opcode/solidity/FalconNTT_{Fwd,Inv}_Opcode.yul`. Results:

### OPT 1 — Persistent data layout
**Not applicable.** The opcode path has no precompile header to copy
data around — `inOffset`/`outOffset` point directly into EVM memory,
so the per-layer `mcopy` never existed in the opcode variant.

### OPT 2 — Fused n⁻¹ scaling
**Ported.** The opcode inverse had the same post-loop scaling pattern
(`REPEAT [12265, 12265]` + `MUL`) applied after the 9-layer butterfly.
Replaced the compact-twiddle source at `s == 8` with `[12265, 10918]`
and removed the entire post-loop scaling block.

- 1 REPEAT (203 gas) + 1 MUL (86 gas) ≈ **~289 gas saved per inverse NTT** on the opcode path.
  (No staticcall overhead or mcopy, so the savings are smaller than on the precompile.)

### OPT 3 — Skip identity STACK at s=8
**Ported on the inverse, NOT on the forward.**

The math is the same on both paths: at `s == 8`, `STACK(K=2, block=256)`
is the identity permutation and could be replaced by two direct writes.

However, on the **forward opcode** the measured effect was a **regression**
(+70 gas): the `switch eq(s, 8)` inside the 9-iteration loop evaluates 9
times and costs ~8 gas each, which outweighs the 60 gas saved by eliminating
the single STACK call. Unlike the precompile path, the opcode has no
`staticcall` overhead (~100 gas/call) to amortize the switch cost.

OPT 3 was therefore reverted on the forward opcode but kept on the
**inverse opcode**, where the net measured effect is positive
(~60 gas saved on top of OPT 2's ~319).

- Inverse opcode: ADD → `merged[0..1024]` (= `B+4096`), SUB → `merged[1024..2048]` (= `B+5120`).

Key lesson: optimizations that reduce precompile gas because of call-frame
overhead do not always translate to the opcode path, where the baseline
per-op cost is 10× smaller. Every candidate optimization must be measured,
not projected.

### Opcode v2 measured impact

| NTT | Opcode v1 | Opcode v2 | Δ | % |
|---|---|---|---|---|
| Forward | 7,640 | **7,640** (no change, OPT 3 reverted) | 0 | 0% |
| Inverse | 7,353 | **6,955** | −398 | −5.4% |
| **Roundtrip** | **14,993** | **14,595** | **−398** | **−2.7%** |

The only net-positive optimization on the opcode path is OPT 2 (fused
n⁻¹ scaling), which applies only to the inverse.

---

## Applied to Dilithium NTT (FIPS 204)

All three optimizations (OPT 1, OPT 2, OPT 3) port directly to the Dilithium
NTT contracts (`DilithiumNTT_Fwd.sol`, `DilithiumNTT_Inv.sol`), scaled for
N=256, q=8380417, LOGN=8:

- **OPT 1**: data persistent at `B+2144`, buffer = 8,384 bytes (vs 14,720 for Falcon N=512)
- **OPT 2**: fused twiddle at s=7 = `[n_inv, n_inv × INV_PSI_REV[1] mod q]` = `[0x7f6021, 0xb662]`
  where `n_inv = pow(256, q-2, 8380417) = 8347681`
- **OPT 3**: at s=7 (first layer fwd / last layer inv), STACK(K=2, block=128) is identity → ADD/SUB write directly to data halves

Verified bit-exact against textbook NTT (5 random roundtrips + Dirac delta + convolution + Python reference hash `0x6965470e3251...`).

| NTT | Pure Yul | VECOP | Speedup |
|---|---|---|---|
| Forward | 196,753 | **12,046** | **16.33×** |
| Inverse | 215,199 | **12,037** | **17.88×** |

Smaller speedup vs Falcon (~22× on the larger N=512) because of staticcall amortization: each Dilithium NTT uses 5×8 = 40 staticcalls (vs 5×9 = 45 for Falcon), but each call processes only N=256 lanes (vs 512), so the relative overhead of header construction and call frame is larger.
