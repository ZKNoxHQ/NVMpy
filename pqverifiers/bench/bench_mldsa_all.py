import sys, json
sys.path.insert(0, __import__("os").path.dirname(__file__))
from _paths import *
from bench_mldsa import *

LV = {"44": ("ZKNOX_dilithium", "ZKNOX_dilithium_nvmpy"), "65": ("ZKNOX_dilithium65", "ZKNOX_dilithium65_nvmpy"),
      "87": ("ZKNOX_dilithium87", "ZKNOX_dilithium87_nvmpy")}


def acvp(chain, gb, v, lvl):
    if lvl == "44": return None
    d = json.load(open(f"{ED}/test/KAT/mldsa{lvl}_vectors.json"))["vectors"]
    agree = 0
    for x in d:
        comp, _ = call(chain, gb, "measureCtx(address,bytes,bytes,bytes,bytes)", ["address", "bytes", "bytes", "bytes", "bytes"],
                       [v, bytes.fromhex(x["blob"][2:]), bytes.fromhex(x["msg"][2:]), bytes.fromhex(x["sig"][2:]), bytes.fromhex(x["ctx"][2:])])
        ok = (not comp.is_error) and decode(["uint256", "bool"], comp.output)[1]
        agree += ok == (str(x["valid"]) == "True")
    return agree, len(d)


def run(lvl, ngas=10, nall=100):
    chain, gb = setup()
    vecs = json.load(open(f"{ED}/nvmpy_vectors/kat{lvl}.json"))["vectors"]
    a, b = LV[lvl]
    v = deploy(chain, artifact(f"{OUT}/{a}.sol/{a}.json")[0], ["address"], [H170])
    vv = deploy(chain, artifact(f"{OUT}/{b}.sol/{b}.json")[0], ["address"], [H170])
    r1 = measure(chain, gb, v, vecs, ngas); r2 = measure(chain, gb, vv, vecs, nall)
    m1 = sum(g for g, _ in r1) // ngas; m2 = sum(g for g, _ in r2[:ngas]) // ngas
    print(f"ML-DSA-{lvl}: sizes repo {code_size(chain, v)} nvmpy {code_size(chain, vv)}")
    print(f"  repo  KAT0 {r1[0][0]:>10,} mean0..{ngas-1} {m1:>10,}  ok {sum(o for _, o in r1)}/{ngas}")
    print(f"  nvmpy KAT0 {r2[0][0]:>10,} mean0..{ngas-1} {m2:>10,}  ok {sum(o for _, o in r2)}/{nall}  ({(r2[0][0]-r1[0][0])/r1[0][0]*100:+.1f} %)")
    for name, addr in (("repo", v), ("nvmpy", vv)):
        a_ = acvp(chain, gb, addr, lvl)
        if a_: print(f"  ACVP sigVer/sigGen vectors, {name}: decision as expected {a_[0]}/{a_[1]}")


if __name__ == "__main__":
    for lvl in sys.argv[1:]:
        run(lvl)
