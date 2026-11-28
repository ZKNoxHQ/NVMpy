#!/usr/bin/env bash
# Regenerates the generated sources of the overlay and checks that they are unchanged.
#   ZKNOX_NTT_falcon8_vecop.sol, ZKNOX_NTT_falcon1024_vecop.sol (+ vecop_tables1024.hex),
#   ZKNOX_NTT_dilithium_vecop.sol. The models (vntt.py, vnttb.py) run on the VECOP mirror of
#   tools/gasbench; vnttb.py --check needs build/ethdilithium/pythonref (setup.sh).
set -euo pipefail
H="$(cd "$(dirname "$0")" && pwd)"
O="$H/../overlay"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cd "$T"
python3 "$H/gen_falcon_vecop.py" 512 > ZKNOX_NTT_falcon8_vecop.sol
python3 "$H/gen_falcon_vecop.py" 1024 > ZKNOX_NTT_falcon1024_vecop.sol
python3 "$H/gen_mldsa_vecop.py" > ZKNOX_NTT_dilithium_vecop.sol
st=0
for f in ZKNOX_NTT_falcon8_vecop.sol ZKNOX_NTT_falcon1024_vecop.sol; do
  cmp -s "$f" "$O/ethfalcon/src/nvmpy/$f" && echo "same  $f" || { echo "DIFF  $f"; st=1; }
done
cmp -s vecop_tables1024.hex "$O/ethfalcon/test/vecop_tables1024.hex" && echo "same  vecop_tables1024.hex" || { echo "DIFF  vecop_tables1024.hex"; st=1; }
cmp -s ZKNOX_NTT_dilithium_vecop.sol "$O/ethdilithium/src/nvmpy/ZKNOX_NTT_dilithium_vecop.sol" && echo "same  ZKNOX_NTT_dilithium_vecop.sol" || { echo "DIFF  ZKNOX_NTT_dilithium_vecop.sol"; st=1; }
exit $st
