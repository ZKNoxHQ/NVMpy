"""Build ZKNOX_NTT_NVMpy_Inv.sol by substituting the hex + fused constants."""
import os, re
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

with open(os.path.join(HERE, "falcon_twiddles_inv.hex")) as f:
    new_hex = f.read().strip()

with open(os.path.join(ROOT, "solidity/src/FalconNTT_Inv.sol")) as f:
    src = f.read()

# Rename the contract.
src = re.sub(r'contract FalconNTT_Inv', 'contract ZKNOX_NTT_NVMpy_Inv', src)

# Replace the INV_TWIDDLES hex.
src = re.sub(r'(bytes constant INV_TWIDDLES = hex")[0-9a-fA-F]+(";)',
             lambda m: m.group(1) + new_hex + m.group(2), src)

# Replace the fused s=8 constant.
# NVMpy had:  0x00002fe900002aa6000000000000000000000000000000000000000000000000
# = [12265, 10918] — 10918 = 12265 * 10810 mod 12289 (NVMpy's psi_inv_rev[1]=10810)
# falcon psi_inv_rev[1] = 1479, so fused T = 12265 * 1479 mod 12289 = 1371 = 0x055b
# New:       0x00002fe90000055b000000000000000000000000000000000000000000000000
OLD_FUSED = "0x00002fe900002aa6000000000000000000000000000000000000000000000000"
NEW_FUSED = "0x00002fe90000055b000000000000000000000000000000000000000000000000"
count = src.count(OLD_FUSED)
assert count == 1, f"expected 1 occurrence, found {count}"
src = src.replace(OLD_FUSED, NEW_FUSED)

# Update the OPT 2 comment too so readers don't get confused.
src = src.replace(
    "Compact [1, 10810] × n^-1 (=12265) = [12265, 10918].",
    "Compact [1, 1479] × n^-1 (=12265) = [12265, 1371].   // falcon convention: psi_inv_rev[1] = 1479"
)
src = src.replace(
    "(12265 * 10810 mod 12289 = 10918)",
    "(12265 * 1479 mod 12289 = 1371)"
)

# Add new header.
old_header = '/// @title FalconNTT_Inv — Inverse NTT'
new_header = '''/// @title ZKNOX_NTT_NVMpy_Inv — Inverse NTT for ETHFALCON (falcon twiddles, NVMpy precompile backend)
/// @dev Bit-exact with stateless ZKNOX_NTTINV in ZKNOX_NTT.sol: same GS-DIF structure,
///      same psi_inv_rev table (INV_PSI=10302 under falcon convention), but uses NVMpy's
///      precompile-accelerated ops instead of pure Solidity loops.
/// @dev The only differences vs FalconNTT_Inv.sol (NVMpy baseline):
///      - INV_TWIDDLES constant regenerated with falcon's PSI_INV_REV table.
///      - OPT 2 fused s=8 constant is [12265, 1371] (instead of [12265, 10918]).
///      Structural code is unchanged.
///
/// --- Original FalconNTT_Inv header ---
/// @title FalconNTT_Inv — Inverse NTT'''

src = src.replace(old_header, new_header)

out_path = os.path.join(ROOT, "solidity/src/ZKNOX_NTT_NVMpy_Inv.sol")
with open(out_path, "w") as f:
    f.write(src)
print(f"Wrote {out_path} ({len(src)} bytes)")

# Sanity: make sure the new hex + new fused are both present
assert new_hex in open(out_path).read()
assert NEW_FUSED in open(out_path).read()
assert OLD_FUSED not in open(out_path).read()
print("Sanity checks PASSED")
