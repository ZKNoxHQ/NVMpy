#!/usr/bin/env bash
# pqverifiers: correctness (forge, VECOP = VecopMock) then gas (py-evm harness of tools/gasbench,
# VECOP priced by precompile/vecop_gas_table.go). After setup.sh.
#   QUICK=1  forge only, no py-evm (the ML-DSA py-evm run checks 3 x 100 KAT and takes a while)
set -euo pipefail
H="$(cd "$(dirname "$0")" && pwd)"
B="${PQV_BUILD:-$H/build}"

echo "== forge: Falcon-512 / Falcon-1024 (NIST KAT, products, tampering)"
(cd "$B/ethfalcon" && forge test --match-contract 'NVMpyFalcon(8|1024)Test')
echo "== forge: ML-DSA-44/65/87 (NIST KAT, tampering, w1 against the repo core2 with arbitrary hints)"
(cd "$B/ethdilithium" && FOUNDRY_PROFILE=nvmpy forge test --match-contract 'NVMpy(MLDSA|Core2)Test' -vv)
[ "${QUICK:-0}" = 1 ] && exit 0
if ! python3 -c "import eth, eth_abi" 2>/dev/null; then
  echo "py-evm and eth_abi missing (tools/gasbench): python3 -m pip install py-evm eth-abi" >&2
  exit 1
fi

cd "$H/bench"
echo "== VecopMock against the VECOP mirror (fuzz)"
python3 test_mock.py
echo "== Falcon-512";  python3 bench_falcon512.py
echo "== Falcon-1024"; python3 bench_falcon1024.py
echo "== ML-DSA";      python3 bench_mldsa_all.py 44 65 87
echo "== VECOP calls per verification"; python3 count_calls.py
echo "== segments";  python3 probe_mldsa44.py; python3 probe_parts.py; python3 probe512.py
echo "== Keccak (SHAKE) share";         python3 shake_share.py
echo "== Keccak-f[1600] bitsliced on VECOP"; python3 bench_keccak.py
