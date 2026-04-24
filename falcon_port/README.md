# ETHFALCON — NVMpy port (precompile 0x20 track)

This directory contains the NVMpy-accelerated variant of the
[ZKNOX ethfalcon](https://github.com/zknoxhq/falcon) verifier, using
the VECOP precompile at address `0x20` for hardware-accelerated NTT.

## Files

Under `../solidity/src/`:

| File | Role |
|---|---|
| `ZKNOX_NTT_NVMpy_Fwd.sol` | Forward NTT contract (fork of `FalconNTT_Fwd.sol` with falcon's `psi_rev` table) |
| `ZKNOX_NTT_NVMpy_Inv.sol` | Inverse NTT contract (fork of `FalconNTT_Inv.sol` with falcon's `psi_inv_rev` table and fused s=8 twiddles) |
| `ZKNOX_NTT_NVMpy.sol` | HALFMUL wrapper (Compact/Expand/VecMulMod + NVMpy HALFMUL chain) |
| `ZKNOX_HashToPoint_NVMpy.sol` | Keccak-based `hashToPointEVM`, standalone copy |
| `ZKNOX_falcon_core_NVMpy.sol` | Core verification (`falcon_core_nvmpy` + `_nvmpy_falcon_normalize`) |
| `ZKNOX_ethfalcon_NVMpy.sol` | Top-level verifier contract with `verify(h, salt, s2, ntth)` |

Under `../solidity/test/`:

| File | Role |
|---|---|
| `ZKNOX_ethfalcon_NVMpy.t.sol` | Test harness: `testVector0..4`, `testHALFMUL`, `testAll` |

Under `./`:

| File | Role |
|---|---|
| `falcon_test_vectors.py` | 6 vectors extracted from `falcon/test/NTT.t.sol` |
| `falcon_psi_tables.py` | `PSI_REV` / `PSI_INV_REV` tables verbatim from `ZKNOX_NTT.sol` |
| `falcon_twiddles_fwd.hex` | Regenerated NVMpy-layout forward twiddle blob (4128 bytes) |
| `falcon_twiddles_inv.hex` | Regenerated inverse twiddle blob (4128 bytes) |
| `test_vectors_all.json` | All 5 testVectors extracted from `ethfalcon_core.t.sol` |
| `regen_twiddles.py` | Generator: falcon PSI tables → NVMpy-layout blobs |
| `crosscheck_all.py` | Python master regression (10/10 PASS) |
| `sim_solidity_pipeline.py` | High-fidelity Python simulation of Solidity pipeline |
| `build_fwd_sol.py`, `build_inv_sol.py`, `build_test_sol.py` | Code generators |

Under `../`:

| File | Role |
|---|---|
| `test_ethfalcon_nvmpy.sh` | Geth + cast harness to run the test on-chain |

## Approach

1. **falcon twiddle convention is different from NVMpy.** falcon uses
   `PSI=8974` for forward (`psi_rev` table) and `PSI=10302` for inverse.
   NVMpy uses these swapped. So `falcon.NTTFW(a) ≠ NVMpy.ntt_forward(a)`.
2. Since test vectors are encoded in falcon's NTT domain (`ntth` is in
   falcon-NTT), we **regenerate the NVMpy twiddle tables** using falcon's
   `PSI_REV` / `PSI_INV_REV` values — preserving the NVMpy structure (layer
   offsets, packed format) but substituting the twiddle values.
3. All optimizations (OPT 1 persistent data, OPT 2 fused n⁻¹ at s=8,
   OPT 3 skip identity STACK) remain applicable with the new twiddles.
   The fused s=8 constant is adjusted: `[N_INV, N_INV × psi_inv_rev[1] mod Q]`
   = `[12265, 1371]` (instead of `[12265, 10918]` for NVMpy).

## Validation

Run `python3 crosscheck_all.py` for full regression (10 checks, all PASS):

- Internal consistency of falcon vectors (negacyclic convolution)
- Python falcon NTT reference matches test vectors
- NVMpy structure + regenerated twiddles produces bit-exact output

Run `bash ../test_ethfalcon_nvmpy.sh [GETH_DIR]` for on-chain verification.
Expected output:
```
  PASS  testVector0 (ethfalcon_core.t.sol vector 0)
  PASS  testVector1
  PASS  testVector2
  PASS  testVector3
  PASS  testVector4
  PASS  testHALFMUL (NTT.t.sol vectors, bit-exact)

  Results: 6 passed, 0 failed
```

## Next steps

- Opcode track (`solidity2/`): duplicate the port with Yul + verbatim for 0x4c.
- SHAKE variant (later): requires also porting SHAKE256 XOF for NIST-compliant hashToPoint.
- Gas benchmarks vs pure-Solidity ZKNOX_ethfalcon.
