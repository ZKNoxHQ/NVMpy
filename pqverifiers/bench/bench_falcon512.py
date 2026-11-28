import sys
sys.path.insert(0, __import__("os").path.dirname(__file__))
from _paths import *
from pqbench import *
from eth_abi import decode
OUT = str(EF_OUT)
chain = new_chain({HELPER: helper_runtime(f"{EF}/test/f1600_zknox.hex")})
f8 = deploy(chain, artifact(f"{OUT}/ZKNOX_falcon8.sol/ZKNOX_falcon8.json")[0], ["address"], [HELPER])
f8v = deploy(chain, artifact(f"{OUT}/ZKNOX_falcon8_nvmpy.sol/ZKNOX_falcon8_nvmpy.json")[0], ["address"], [HELPER])
gb = deploy(chain, artifact(f"{OUT}/GasBench.sol/FalconGasBench.json")[0])
print("runtime sizes: falcon8", code_size(chain, f8), "| falcon8 nvmpy", code_size(chain, f8v))
kats = [bytes.fromhex(l.strip()[2:]) for l in open(BENCH / "kat512.txt")]
res = {f8: [], f8v: []}
for k, blob in enumerate(kats[:10]):
    m, salt, s2, ntth = decode(["bytes", "bytes", "uint256[]", "uint256[]"], blob)
    for v in (f8, f8v):
        comp, _ = call(chain, gb, "measure(address,bytes,bytes,uint256[],uint256[])",
                       ["address", "bytes", "bytes", "uint256[]", "uint256[]"], [v, m, salt, s2, ntth])
        assert not comp.is_error, comp.error
        g, ok = decode(["uint256", "bool"], comp.output)
        assert ok
        res[v].append(g)
for name, v in (("falcon8 (repo)", f8), ("falcon8 + VECOP", f8v)):
    r = res[v]
    print(f"{name:18s} KAT0 {r[0]:>9,}  mean0..9 {sum(r)//len(r):>9,}  max {max(r):>9,}")
blob = bytes.fromhex(open(BENCH / "vec512_repo.txt").read().strip()[2:])
m, salt, s2, ntth = decode(["bytes", "bytes", "uint256[]", "uint256[]"], blob)
for name, v in (("falcon8 (repo)", f8), ("falcon8 + VECOP", f8v)):
    comp, _ = call(chain, gb, "measure(address,bytes,bytes,uint256[],uint256[])",
                   ["address", "bytes", "bytes", "uint256[]", "uint256[]"], [v, m, salt, s2, ntth])
    g, ok = decode(["uint256", "bool"], comp.output); assert ok
    print(f"{name:18s} repo test vector (falcon8.t.sol, 650,242 in forge): {g:,}")
