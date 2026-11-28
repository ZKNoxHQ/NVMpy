"""Gas spent inside the Keccak-f helper (SHAKE) during one verification, repo vs NVMpy, KAT0."""
import sys, json
sys.path.insert(0, __import__("os").path.dirname(__file__))
from _paths import *
from pqbench import *
import nvmevm
from eth_abi import decode

H170 = bytes.fromhex("000000000000000000000000000000000000f170")
ACC = {"gas": 0, "calls": 0}
_orig = nvmevm.NVMComputation.apply_message.__func__


def _apply(cls, state, message, transaction_context, parent_computation=None):
    c = _orig(cls, state, message, transaction_context, parent_computation) if parent_computation is not None \
        else _orig(cls, state, message, transaction_context)
    if message.code_address in (HELPER, H170):
        ACC["gas"] += message.gas - c.get_gas_remaining(); ACC["calls"] += 1
    return c


nvmevm.NVMComputation.apply_message = classmethod(_apply)


def run(chain, gb, sig, types, args):
    ACC.update(gas=0, calls=0)
    comp, _ = call(chain, gb, sig, types, args)
    g, ok = decode(["uint256", "bool"], comp.output); assert ok
    return g, ACC["gas"], ACC["calls"]


def main():
    rows = []
    OUT = str(EF_OUT)
    chain = new_chain({HELPER: helper_runtime(f"{EF}/test/f1600_zknox.hex")})
    gb = deploy(chain, artifact(f"{OUT}/GasBench.sol/FalconGasBench.json")[0])
    m, salt, s2, ntth = decode(["bytes", "bytes", "uint256[]", "uint256[]"], bytes.fromhex(open(BENCH / "kat512.txt").readline().strip()[2:]))
    T = ["address", "bytes", "bytes", "uint256[]", "uint256[]"]
    for name, a in (("Falcon-512 repo", "ZKNOX_falcon8"), ("Falcon-512 NVMpy", "ZKNOX_falcon8_nvmpy")):
        v = deploy(chain, artifact(f"{OUT}/{a}.sol/{a}.json")[0], ["address"], [HELPER])
        rows.append((name,) + run(chain, gb, "measure(address,bytes,bytes,uint256[],uint256[])", T, [v, m, salt, s2, ntth]))
    TAB = bytes.fromhex("0000000000000000000000000000000000007ab1")
    chain = new_chain({HELPER: helper_runtime(f"{EF}/test/f1600_zknox.hex"),
                       TAB: bytes.fromhex(open(f"{EF}/test/vecop_tables1024.hex").read().strip())})
    gb = deploy(chain, artifact(f"{OUT}/GasBench.sol/FalconGasBench.json")[0])
    x = json.load(open(f"{EF}/test/falcon1024_vectors.json"))["kat"][0]
    args = [bytes.fromhex(x["msg"][2:]), bytes.fromhex(x["salt"][2:]), [int(t, 0) if isinstance(t, str) else t for t in x["s2"]], [int(t, 0) if isinstance(t, str) else t for t in x["ntth"]]]
    v = deploy(chain, artifact(f"{OUT}/ZKNOX_falcon1024.sol/ZKNOX_falcon1024.json")[0], ["address"], [HELPER])
    rows.append(("Falcon-1024 repo",) + run(chain, gb, "measure(address,bytes,bytes,uint256[],uint256[])", T, [v] + args))
    v = deploy(chain, artifact(f"{OUT}/ZKNOX_falcon1024_nvmpy.sol/ZKNOX_falcon1024_nvmpy.json")[0], ["address", "address"], [HELPER, TAB])
    rows.append(("Falcon-1024 NVMpy",) + run(chain, gb, "measure(address,bytes,bytes,uint256[],uint256[])", T, [v] + args))
    from bench_mldsa import setup, OUT as MO
    for lvl, a, b in (("44", "ZKNOX_dilithium", "ZKNOX_dilithium_nvmpy"), ("65", "ZKNOX_dilithium65", "ZKNOX_dilithium65_nvmpy"),
                      ("87", "ZKNOX_dilithium87", "ZKNOX_dilithium87_nvmpy")):
        chain, gb = setup()
        x = json.load(open(f"{ED}/nvmpy_vectors/kat{lvl}.json"))["vectors"][0]
        A = [bytes.fromhex(x["key"][2:]), bytes.fromhex(x["msg"][2:]), bytes.fromhex(x["sig"][2:])]
        for tag, c in (("repo", a), ("NVMpy", b)):
            v = deploy(chain, artifact(f"{MO}/{c}.sol/{c}.json")[0], ["address"], [H170])
            rows.append((f"ML-DSA-{lvl} {tag}",) + run(chain, gb, "measure(address,bytes,bytes,bytes)", ["address", "bytes", "bytes", "bytes"], [v] + A))
    for name, g, h, n in rows:
        print(f"{name:20s} total {g:>10,}  helper Keccak {h:>9,} ({n} calls, {100*h/g:4.1f} %)  rest {g-h:>9,}")


if __name__ == "__main__":
    main()
