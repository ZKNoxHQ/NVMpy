# ETHFALCON verification via NVMpy precompile (0x20)

Measured on an Intel i7-1370P laptop with AVX2, against a geth fork
registering the VECOP precompile at address `0x20`. Numbers are the
execution portion of `eth_estimateGas` (total minus calldata intrinsic)
averaged over 5 test vectors for the `verify` entrypoint, and a single
vector 0 sample for isolated components.

## Main result

| Verifier | Execution gas | vs baseline |
|---|---|---|
| Baseline `ZKNOX_ethfalcon` (pure-Yul) | **1,480,158** | 1.00× |
| `ZKNOX_ethfalcon_NVMpy.verify` | **370,790** | **3.99×** |
| `ZKNOX_ethfalcon_NVMpy.verifyPacked` | **319,986** | **4.63×** |
| `ZKNOX_ethfalcon_NVMpy.verifyCore` | **287,509** | **5.15×** |
| `ZKNOX_ethfalcon_NVMpy.verifyCorePacked` | **227,639** | **6.50×** |

## Primitive costs

| Primitive | Gas (public API) |
|---|---|
| `halfMul` (compact I/O) | 119,030 |
| `halfMulPacked` (uint32 BE I/O) | **59,469** |
| `nttForward` (expanded I/O) | 327,753 |
| `nttInverse` (expanded I/O) | 327,785 |

## Isolated kernel costs (gasleft() deltas)

| Kernel | Gas |
|---|---|
| `_nttFwdPacked` (45 staticcalls to 0x20) | 16,513 |
| `_nttInvPacked` (43 staticcalls to 0x20) | 16,523 |
| `_vecMulModPacked` (1 staticcall) | 825 |
| `halfMul kernel` (compact I/O internal) | 71,587 |
| `halfMul kernel PACKED` (no unpack) | 33,799 |
| `_hashToPointEVMInline` (expanded, 16KB) | 94,161 |
| `_hashToPointEVMCompact` (1KB output) | 112,404 |

## Architecture notes

- **Compact format**: falcon's native `uint256[32]` where each word packs
  16 × uint16 LE coefficients. Used by `verify` / `verifyCore` / `halfMul`
  for backward compatibility with the original ethfalcon ABI.

- **Packed uint32 BE format**: NVMpy-native layout — 2048 bytes holding
  512 × uint32 big-endian lanes, matching the VECOP precompile's input
  contract. Used by `verifyPacked` / `verifyCorePacked` / `halfMulPacked`.
  Skips the `_unpackCompactToU32` step (~15K gas per unpack avoided).

- **HALFMUL pipeline**: single contract, all NTT logic inlined. Coefficients
  stay in a 32KB scratch buffer as packed uint32 throughout — no
  cross-contract calls, no `uint256[](512)` marshalling.

- **Normalize**: pure EVM (1024 iterations over centered squares, integer
  arithmetic). Not accelerable by the current precompile op set
  (`+`, `-`, `*`, REPEAT, STACK) because `min(x, Q-x)` and squared-sum on
  uint64 both fall outside modular Fq arithmetic.

## Key files

```
solidity/src/
  ZKNOX_NTT_NVMpy_Fast.sol        # abstract, NTT primitives on packed u32 BE
  ZKNOX_HashToPoint_NVMpy.sol     # standalone Keccak-CTR XOF helper
  ZKNOX_ethfalcon_NVMpy.sol       # verifier, 15,940 bytes of bytecode
  baseline/                        # pure-Yul ZKNOX_ethfalcon reference
```

## Reproducing

```bash
./test_ethfalcon_nvmpy.sh ~/go-ethereum
```

