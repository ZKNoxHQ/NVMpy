#!/usr/bin/env bash
# pqverifiers: upstream ETHFALCON and ETHDILITHIUM at the pinned commits + the NVMpy overlay.
#   build/ethfalcon      ZKNoxHQ/ETHFALCON    exp/falcon1024 189c486 (falcon8 = Falcon-512, falcon1024)
#   build/ethdilithium   ZKNoxHQ/ETHDILITHIUM mldsa87        d46aa70 (ML-DSA-44/65/87)
# then the ML-DSA KAT files of the benches and forge build of both.
# ETHFALCON_URL / ETHDILITHIUM_URL / PQV_BUILD override the sources and the build folder.
set -euo pipefail
H="$(cd "$(dirname "$0")" && pwd)"
B="${PQV_BUILD:-$H/build}"
EF_URL="${ETHFALCON_URL:-https://github.com/ZKNoxHQ/ETHFALCON.git}"
ED_URL="${ETHDILITHIUM_URL:-https://github.com/ZKNoxHQ/ETHDILITHIUM.git}"
EF_REV=189c4860e55ea74cb4f0770e6f69a3679454c0e6
ED_REV=d46aa70004de4ef9cd39c37a14154189d258495a

fetch_rev() {
  local dir=$1 url=$2 rev=$3
  if [ ! -d "$dir/.git" ]; then
    mkdir -p "$dir"; git -C "$dir" init -q; git -C "$dir" remote add origin "$url"
  fi
  git -C "$dir" cat-file -e "$rev^{commit}" 2>/dev/null \
    || git -C "$dir" fetch -q --depth 1 origin "$rev" 2>/dev/null \
    || git -C "$dir" fetch -q origin '+refs/heads/*:refs/remotes/origin/*'
  git -C "$dir" checkout -q -f --detach "$rev"
  git -C "$dir" submodule update -q --init --recursive
  echo "$(basename "$dir"): $(git -C "$dir" log -1 --format='%h %s' | cut -c1-90)"
}

# the ML-DSA KAT keys are expanded by ETHDILITHIUM's pythonref (dilithium_py): polyntt, pycryptodome
if ! python3 -c "import polyntt, Crypto" 2>/dev/null; then
  echo "missing Python modules for the ML-DSA KAT keys (polyntt, pycryptodome), install them with:" >&2
  echo "  python3 -m pip install 'polyntt @ git+https://github.com/ZKNoxHQ/NTT.git@main#subdirectory=assets/pythonref/' pycryptodome" >&2
  exit 1
fi

echo "== upstream"
fetch_rev "$B/ethfalcon" "$EF_URL" "$EF_REV"
fetch_rev "$B/ethdilithium" "$ED_URL" "$ED_REV"

echo "== overlay"
cp -r "$H/overlay/ethfalcon/." "$B/ethfalcon/"
cp -r "$H/overlay/ethdilithium/src" "$H/overlay/ethdilithium/test" "$B/ethdilithium/"
grep -q '^\[profile.nvmpy\]' "$B/ethdilithium/foundry.toml" || cat "$H/overlay/ethdilithium/foundry.nvmpy.toml" >> "$B/ethdilithium/foundry.toml"

echo "== ML-DSA NIST KAT (keys in the calldata form of ZKNOX_dilithium{,65,87})"
mkdir -p "$B/ethdilithium/nvmpy_vectors" "$B/ethdilithium/test/KAT/nvmpy"
for l in 44 65 87; do
  f="$B/ethdilithium/nvmpy_vectors/kat$l.json"
  [ -s "$f" ] || { (cd "$B/ethdilithium" && python3 "$H/gen/gen_kat_mldsa.py" "$l" 100 "$f.tmp") && mv "$f.tmp" "$f"; }
  python3 -c "import json,sys; d=json.load(open(sys.argv[1])); d['vectors']=d['vectors'][:10]; d['count']=10; json.dump(d, open(sys.argv[2],'w'))" \
    "$f" "$B/ethdilithium/test/KAT/nvmpy/kat${l}_10.json"
done

echo "== forge build"
(cd "$B/ethfalcon" && forge build)
(cd "$B/ethdilithium" && FOUNDRY_PROFILE=nvmpy forge build)
echo "ok: $B"
