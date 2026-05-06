# Falcon-512 NIST verification via NVMpy

NIST FIPS 205 compliant Falcon-512 signature verification, accelerated by:
- **NVMpy precompile** (0x20) for the modular vector arithmetic (NTT)
- **SHAKE-256 precompile** (0x21) for the NIST-mandated hash-to-point XOF

The contract `ZKNOX_falcon_NVMpy` is a drop-in replacement for `ZKNOX_falcon`
from the falcon repo: same external ABI `verify(bytes, bytes, uint256[], uint256[])`,
NIST-compliant by construction (verified against the official KAT vectors).

## Compliance result

```
🎯 NIST FIPS 205 compliance: 100/100 vectors validated
   File: falcon512-KAT.rsp (NIST round 3 KAT submission)
```

Every signature in the official Falcon round-3 KAT submission verifies
correctly through `ZKNOX_falcon_NVMpy`, with bit-exact equivalence to the
reference pure-Yul `ZKNOX_falcon`.

## Main result

| API | Execution gas | Notes |
|---|---|---|
| **`ZKNOX_falcon_NVMpy.verify`** | **373,632** | Inputs already decoded (compact form) |
| `verifyKAT` (full NIST raw inputs) | **~1,540,000** | Includes decompress_KAT + NTTFW_vectorized in pure Yul |

The two figures measure different things and are both relevant:

- **`verify` = 374K gas** is the operational cost when a protocol stores or
  receives signatures in the pre-decoded compact form `(message, salt, s2, ntth)`.
  This is the realistic "production" cost — applications typically decode
  the public key once at registration time and the signature once per call.

- **`verifyKAT` = ~1.54M gas** is the end-to-end cost from raw NIST KAT
  inputs `(pk, sm, mlen)`. The wrapper internally:
  1. `decompress_KAT(pk, sm, mlen)` (~250K gas) — parses the NIST encoding
  2. `_ZKNOX_NTTFW_vectorized(kpub)` (~700K gas, **pure-Yul NTT**, not NVMpy)
  3. `_ZKNOX_NTT_Compact(...)` for both s2 and ntt(pubkey) (~140K gas)
  4. `falcon.verify(message, salt, cs2, ntth)` (374K gas)

  Step 2 uses a pure-Yul NTT helper from the falcon repo (`ZKNOX_NTT_falcon.sol`)
  because it's only used at registration / one-time decoding, not per verification.
  Future optimization: route this through the NVMpy precompile too, dropping
  it from ~700K to ~17K gas, bringing `verifyKAT` to ~~1.54M~~ ~~~860K gas.

For comparison, the equivalent ETHFALCON variant (Keccak-CTR, faster but not
NIST-compliant) measured `verify` at **370,790 gas** — meaning **NIST compliance
costs less than 1% extra gas** when both precompiles are available.

The pure-Yul baseline `ZKNOX_falcon` is estimated at ~2.2M gas (1.48M for the
ETHFALCON portion + ~800K for the SHAKE-256 in pure Solidity, per the
SHAKE-256 EIP draft). The NVMpy speedup on the verify operation alone is
therefore approximately **6×**.

## Reproducing

### Single vector quick-check

```bash
./test_falcon_nvmpy.sh ~/go-ethereum
```

Validates a single KAT vector (extracted from `falconKATS.t.sol`) and
benchmarks the verifier.

### Full NIST KAT validation (100 vectors)

```bash
./test_falcon_nist_kat.sh ~/go-ethereum 100
```

Parses the official `falcon512-KAT.rsp` (round 3 NIST submission), invokes
`ZKNOX_falcon_NVMpy.verify` on each of the 100 vectors via the
`ZKNOX_falcon_NVMpy_KATWrapper` (which handles the standard NIST signature
decompression internally).

The script requires both precompiles installed in geth — easiest to run
`test_ethfalcon_nvmpy.sh` first (installs 0x20) then `test_falcon_nvmpy.sh`
(installs 0x21), and finally `test_falcon_nist_kat.sh`.

Expected runtime: ~5–7 minutes for the full 100 vectors.

## Architecture

### Two-precompile pipeline

`ZKNOX_falcon_NVMpy.verify(message, salt, s2, ntth)` runs the following
pipeline entirely on-chain, in a single 32 KB scratch buffer, with no
cross-contract calls beyond the two precompiles:

```
┌─────────────────────────────────────────────────────────────┐
│  hashToPointNIST(salt, message)                             │
│    → staticcall(0x21, [mode=256 | outLen=2048 | salt | msg])│
│    → rejection sampling on 16-bit BE chunks < kq             │
│    → 512 × uint256 in Zq, written to scratch buffer          │
└─────────────────────────────────────────────────────────────┘
                            │
                            ▼
┌─────────────────────────────────────────────────────────────┐
│  HALFMUL: NTT_inv(NTT(s2_compact) × ntth_compact)            │
│    → 2× nttForward via 45 staticcalls to 0x20 (precompile)  │
│    → vecMulMod via 1 staticcall to 0x20                      │
│    → packed uint32 BE buffer throughout                      │
└─────────────────────────────────────────────────────────────┘
                            │
                            ▼
┌─────────────────────────────────────────────────────────────┐
│  Normalize: ‖hashed - s2·pubkey‖² + ‖s2‖² < bound            │
│    → 1024 iterations in pure EVM (centered + squared sum)    │
└─────────────────────────────────────────────────────────────┘
```

### Comparison with ETHFALCON

| | ETHFALCON (Keccak-CTR) | Falcon NIST (SHAKE-256) |
|---|---|---|
| Hash-to-point XOF | Keccak-CTR (NIST departure) | SHAKE-256 (NIST FIPS 202) |
| Hash-to-point precompile | none — uses native SHA3 opcode | 0x21 (SHAKE-256) |
| Hash-to-point gas | ~94,000 (kernel) | ~97,000 (kernel) |
| NTT precompile | 0x20 (NVMpy) | 0x20 (NVMpy) |
| NTT gas | 16,500 fwd / 16,500 inv | identical |
| Total verify gas | 370,790 | 373,632 |
| NIST FIPS 205 compliant | ❌ | ✅ |

The NIST overhead is +2,842 gas (+0.77%). With the SHAKE-256 precompile
available, NIST compliance has effectively no gas cost.

## Test vectors

Two distinct validation surfaces are provided:

1. **Single hardcoded KAT vector** (vector 0 from `falconKATS.t.sol` in the
   falcon repo): used for fast iteration and bench measurement.
2. **Full NIST round-3 KAT file** (`falcon512-KAT.rsp`, 100 vectors): used
   for compliance certification.

Both are validated against the same code path, so passing the 100 KAT
vectors is the strongest evidence of correctness.

## Key files

```
solidity/src/
  falcon_nist/
    ZKNOX_falcon_NVMpy.sol           ★ NIST-compliant verifier (16,231 bytes)
    ZKNOX_HashToPoint_NIST_NVMpy.sol   standalone hashToPointNIST helper
  baseline/
    ZKNOX_falcon_encodings.sol         decompress_KAT (from falcon repo)
    ZKNOX_NTT_falcon.sol               NTT helpers for KAT preparation

solidity/test/
  ZKNOX_falcon_NVMpy.t.sol             single-vector test wrapper
  ZKNOX_falcon_NVMpy_KATWrapper.sol    full KAT decompression + verify

falcon_port/
  falcon512-KAT.rsp                    NIST round 3 KAT (100 vectors)
  test_vectors_nist_falcon.json        single vector for quick test

test_falcon_nvmpy.sh                   single vector validation + bench
test_falcon_nist_kat.sh                full 100-vector NIST KAT validation
test_h2p_nist.sh                       isolated hashToPointNIST validation
```
