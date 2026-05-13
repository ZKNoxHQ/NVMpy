"""Build ZKNOX_NTT_NVMpy_Fwd.sol by substituting the hex constant in FalconNTT_Fwd.sol."""
import os
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

with open(os.path.join(HERE, "falcon_twiddles_fwd.hex")) as f:
    new_hex = f.read().strip()

with open(os.path.join(ROOT, "solidity/src/FalconNTT_Fwd.sol")) as f:
    src = f.read()

import re
# Rename contract, title, and replace TWIDDLES bytes.
src = re.sub(r'contract FalconNTT_Fwd', 'contract ZKNOX_NTT_NVMpy_Fwd', src)

# Replace the TWIDDLES hex blob (everything inside hex"...")
src = re.sub(r'(bytes constant TWIDDLES = hex")[0-9a-fA-F]+(";)',
             lambda m: m.group(1) + new_hex + m.group(2), src)

# Add a header comment near the top, after the @title line.
old_header = '/// @title FalconNTT_Fwd — Forward NTT'
new_header = '''/// @title ZKNOX_NTT_NVMpy_Fwd — Forward NTT for ETHFALCON (falcon twiddles, NVMpy precompile backend)
/// @dev Bit-exact with stateless ZKNOX_NTTFW in ZKNOX_NTT.sol: same CT-DIT structure,
///      same psi_rev table (PSI=8974), but uses NVMpy's precompile-accelerated ops
///      instead of pure Solidity loops.
/// @dev The only differences vs FalconNTT_Fwd.sol (NVMpy baseline):
///      - TWIDDLES constant regenerated with falcon's PSI_REV table.
///      Structural code is unchanged; see OPTIMIZATIONS.md for OPT 1/3 descriptions.
///
/// --- Original FalconNTT_Fwd header ---
/// @title FalconNTT_Fwd — Forward NTT'''

src = src.replace(old_header, new_header)

out_path = os.path.join(ROOT, "solidity/src/ZKNOX_NTT_NVMpy_Fwd.sol")
with open(out_path, "w") as f:
    f.write(src)
print(f"Wrote {out_path} ({len(src)} bytes)")
