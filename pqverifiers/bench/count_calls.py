"""VECOP calls and table gas of one verification (KAT0) for the five NVMpy verifiers."""
import sys, json
sys.path.insert(0, __import__("os").path.dirname(__file__))
from _paths import *
from pqbench import *
import nvmevm
from eth_abi import decode


def stats():
    c = sum(v[0] for v in nvmevm.STATS.values()); g = sum(v[1] for v in nvmevm.STATS.values())
    return c, g


def falcon():
    out = {}
    OUT = str(EF_OUT)
    chain = new_chain({HELPER: helper_runtime(f"{EF}/test/f1600_zknox.hex")})
    v = deploy(chain, artifact(f"{OUT}/ZKNOX_falcon8_nvmpy.sol/ZKNOX_falcon8_nvmpy.json")[0], ["address"], [HELPER])
    gb = deploy(chain, artifact(f"{OUT}/GasBench.sol/FalconGasBench.json")[0])
    m, salt, s2, ntth = decode(["bytes", "bytes", "uint256[]", "uint256[]"], bytes.fromhex(open(BENCH / "kat512.txt").readline().strip()[2:]))
    nvmevm.STATS.clear()
    comp, _ = call(chain, gb, "measure(address,bytes,bytes,uint256[],uint256[])", ["address", "bytes", "bytes", "uint256[]", "uint256[]"], [v, m, salt, s2, ntth])
    assert decode(["uint256", "bool"], comp.output)[1]
    out["Falcon-512"] = stats()
    TAB = bytes.fromhex("0000000000000000000000000000000000007ab1")
    chain = new_chain({HELPER: helper_runtime(f"{EF}/test/f1600_zknox.hex"),
                       TAB: bytes.fromhex(open(f"{EF}/test/vecop_tables1024.hex").read().strip())})
    v = deploy(chain, artifact(f"{OUT}/ZKNOX_falcon1024_nvmpy.sol/ZKNOX_falcon1024_nvmpy.json")[0], ["address", "address"], [HELPER, TAB])
    gb = deploy(chain, artifact(f"{OUT}/GasBench.sol/FalconGasBench.json")[0])
    x = json.load(open(f"{EF}/test/falcon1024_vectors.json"))["kat"][0]
    args = [bytes.fromhex(x["msg"][2:]), bytes.fromhex(x["salt"][2:]), [int(t, 0) if isinstance(t, str) else t for t in x["s2"]], [int(t, 0) if isinstance(t, str) else t for t in x["ntth"]]]
    nvmevm.STATS.clear()
    comp, _ = call(chain, gb, "measure(address,bytes,bytes,uint256[],uint256[])", ["address", "bytes", "bytes", "uint256[]", "uint256[]"], [v] + args)
    assert decode(["uint256", "bool"], comp.output)[1]
    out["Falcon-1024"] = stats()
    return out


def mldsa():
    from bench_mldsa import setup, OUT, H170
    out = {}
    for lvl, b in (("44", "ZKNOX_dilithium_nvmpy"), ("65", "ZKNOX_dilithium65_nvmpy"), ("87", "ZKNOX_dilithium87_nvmpy")):
        chain, gb = setup()
        vv = deploy(chain, artifact(f"{OUT}/{b}.sol/{b}.json")[0], ["address"], [H170])
        x = json.load(open(f"{ED}/nvmpy_vectors/kat{lvl}.json"))["vectors"][0]
        nvmevm.STATS.clear()
        comp, _ = call(chain, gb, "measure(address,bytes,bytes,bytes)", ["address", "bytes", "bytes", "bytes"],
                       [vv, bytes.fromhex(x["key"][2:]), bytes.fromhex(x["msg"][2:]), bytes.fromhex(x["sig"][2:])])
        assert decode(["uint256", "bool"], comp.output)[1]
        out["ML-DSA-" + lvl] = stats()
    return out


if __name__ == "__main__":
    r = {**falcon(), **mldsa()}
    for k, (c, g) in r.items():
        print(f"{k:12s} VECOP calls {c:4d}  table gas {g:>7,}")
