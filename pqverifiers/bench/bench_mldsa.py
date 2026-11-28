import sys, json
sys.path.insert(0, __import__("os").path.dirname(__file__))
from _paths import *
from pqbench import *
from eth_abi import decode
OUT = str(ED_OUT)
H170 = bytes.fromhex("000000000000000000000000000000000000f170")


def setup(extra_contracts=()):
    chain = new_chain({H170: helper_runtime(f"{ED}/test/f1600_170.hex")})
    gb = deploy(chain, artifact(f"{OUT}/GasBench.sol/MLDSAGasBench.json")[0])
    return chain, gb


def measure(chain, gb, v, vecs, n=10):
    out = []
    for x in vecs[:n]:
        comp, _ = call(chain, gb, "measure(address,bytes,bytes,bytes)", ["address", "bytes", "bytes", "bytes"],
                       [v, bytes.fromhex(x["key"][2:]), bytes.fromhex(x["msg"][2:]), bytes.fromhex(x["sig"][2:])])
        assert not comp.is_error, comp.error
        g, ok = decode(["uint256", "bool"], comp.output)
        out.append((g, ok))
    return out


if __name__ == "__main__":
    chain, gb = setup()
    v44 = deploy(chain, artifact(f"{OUT}/ZKNOX_dilithium.sol/ZKNOX_dilithium.json")[0], ["address"], [H170])
    vecs = json.load(open(f"{ED}/nvmpy_vectors/kat44.json"))["vectors"]
    r = measure(chain, gb, v44, vecs)
    print("ML-DSA-44 repo: all ok", all(o for _, o in r), "KAT0", f"{r[0][0]:,}", "mean", f"{sum(g for g, _ in r)//len(r):,}")


def run44(n=10, all_ok_n=100):
    chain, gb = setup()
    vecs = json.load(open(f"{ED}/nvmpy_vectors/kat44.json"))["vectors"]
    v = deploy(chain, artifact(f"{OUT}/ZKNOX_dilithium.sol/ZKNOX_dilithium.json")[0], ["address"], [H170])
    vv = deploy(chain, artifact(f"{OUT}/ZKNOX_dilithium_nvmpy.sol/ZKNOX_dilithium_nvmpy.json")[0], ["address"], [H170])
    print("runtime sizes: repo", code_size(chain, v), "| nvmpy", code_size(chain, vv))
    r1 = measure(chain, gb, v, vecs, n); r2 = measure(chain, gb, vv, vecs, all_ok_n)
    print("44 repo  KAT0", f"{r1[0][0]:,}", "mean", f"{sum(g for g, _ in r1)//len(r1):,}", "ok", all(o for _, o in r1))
    print("44 nvmpy KAT0", f"{r2[0][0]:,}", "mean0..9", f"{sum(g for g, _ in r2[:n])//n:,}", "ok", sum(o for _, o in r2), "/", len(r2))
