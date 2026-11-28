import sys, json
sys.path.insert(0, __import__("os").path.dirname(__file__))
from _paths import *
from pqbench import *
from eth_abi import decode
OUT = str(EF_OUT)
TAB = bytes.fromhex("0000000000000000000000000000000000007ab1")
chain = new_chain({HELPER: helper_runtime(f"{EF}/test/f1600_zknox.hex"),
                   TAB: bytes.fromhex(open(f"{EF}/test/vecop_tables1024.hex").read().strip())})
f10 = deploy(chain, artifact(f"{OUT}/ZKNOX_falcon1024.sol/ZKNOX_falcon1024.json")[0], ["address"], [HELPER])
f10v = deploy(chain, artifact(f"{OUT}/ZKNOX_falcon1024_nvmpy.sol/ZKNOX_falcon1024_nvmpy.json")[0], ["address", "address"], [HELPER, TAB])
gb = deploy(chain, artifact(f"{OUT}/GasBench.sol/FalconGasBench.json")[0])
print("runtime sizes: falcon1024", code_size(chain, f10), "| falcon1024 nvmpy", code_size(chain, f10v), "| tables", code_size(chain, TAB))
vec = json.load(open(f"{EF}/test/falcon1024_vectors.json"))["kat"]
res = {f10: [], f10v: []}
for v in vec[:10]:
    args = [bytes.fromhex(v["msg"][2:]), bytes.fromhex(v["salt"][2:]), [int(x, 0) if isinstance(x, str) else x for x in v["s2"]], [int(x, 0) if isinstance(x, str) else x for x in v["ntth"]]]
    for a in (f10, f10v):
        comp, _ = call(chain, gb, "measure(address,bytes,bytes,uint256[],uint256[])",
                       ["address", "bytes", "bytes", "uint256[]", "uint256[]"], [a] + args)
        assert not comp.is_error, comp.error
        g, ok = decode(["uint256", "bool"], comp.output); assert ok
        res[a].append(g)
for name, a in (("falcon1024 (repo)", f10), ("falcon1024 + VECOP", f10v)):
    r = res[a]
    print(f"{name:20s} KAT0 {r[0]:>10,}  mean0..9 {sum(r)//len(r):>10,}  max {max(r):>10,}")
