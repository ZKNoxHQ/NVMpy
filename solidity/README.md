# NVMpy — Solidity contracts for the VECOP precompile (0x20)

This directory contains the Solidity / Forge contracts that exercise the
VECOP **precompile** at address `0x20`. The current ABI uses a 96-byte
header followed by `2*N` packed big-endian `uint32` lanes, and returns
`N` big-endian `uint32` values. See `EIPs/eip-nvmpy.md` for the full spec.

The native **opcode** variant (`0x4c`) lives in `../solidity2/src/` as
pure Yul files — see `../opcode/` for the integration script.

---

## Files

```
solidity/src/
├── FalconNTT_Fwd.sol       Forward NTT (9 layers, calls precompile 0x20)
├── FalconNTT_Inv.sol       Inverse NTT (9 layers + fused n^-1 at s=8)
├── FalconNTT_Packed.sol    Test harness: roundtrip, zero, linearity, range,
│                              polymul identity, convolution — + gas hooks
├── FalconNTT_Yul.sol       Pure Yul baseline (427K / 464K gas) for comparison
├── Chain8.sol              Small benchmark contract (8-long chain of ops)
└── VecOpBench.sol          Per-op gas microbenchmarks
```

The `FalconNTT_Fwd` and `FalconNTT_Inv` contracts keep their packed data
persistently at offset `B+2144` across all NTT layers. See `OPTIMIZATIONS.md`
at the project root for the history of the three optimizations applied
(`OPT 1` persistent data, `OPT 2` fused n⁻¹ scaling, `OPT 3` skip identity
STACK at s=8).

## Running the tests

From the repo root, the precompile pipeline is fully automated:

```bash
make test_precompile      # build geth + precompile, deploy, run 6 tests + gas
make test_compare         # precompile + opcode side-by-side (hash cross-check)
```

Both scripts start a `--dev` geth node, forge-build this directory, deploy
`FalconNTT_Packed` and `FalconNTT_Yul`, then call each test function via
`cast call` and read `gasNttForward()` / `gasNttInverse()`.

## Test cases exposed by `FalconNTT_Packed`

| Test | Property |
|---|---|
| `testRoundtrip()` | `iNTT(NTT(a)) == a` |
| `testZero()` | `NTT(0) == 0` and `iNTT(0) == 0` |
| `testLinearity()` | `NTT(a+b) == NTT(a) + NTT(b) (mod Q)` |
| `testRange()` | All NTT and iNTT outputs `< Q = 12289` |
| `testPolyMulIdentity()` | `a × [1,0,...,0] == a` via frequency-domain multiplication |
| `testConvolution()` | `[1,2,3] * [4,5] == [4,13,22,15,0,...]` |

## Gas (calibrated, Intel i7-1370P + AVX2)

| | Pure Yul | Precompile (v1) | Precompile (v2, OPT 1+2+3) |
|---|---|---|---|
| Forward | 427,040 | 19,786 | **17,432** (measured) |
| Inverse | 463,695 | 20,541 | **17,442** (measured) |
| **Roundtrip** | **890,735** | **40,327** | **34,874** |
