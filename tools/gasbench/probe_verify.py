import json, nvmevm as E
from _paths import ROOT, OUT, KAT
code = E.load_runtime(str(OUT / "Probe_falcon_NVMpy.sol/Probe_falcon_NVMpy.json"))
chain = E.make_chain({E.CONTRACT: code})
v = json.load(open(KAT))[0]
s2 = "[" + ",".join(map(str, v["s2"])) + "]"; pk = "[" + ",".join(map(str, v["pkc"])) + "]"
data = E.calldata("verifyProfiled(bytes,bytes,uint256[],uint256[])", "0x"+v["msg_hex"], "0x"+v["salt_hex"], s2, pk)
comp, g = E.call(chain, E.CONTRACT, data)
w = [int.from_bytes(comp.output[32*i:32*i+32], "big") for i in range(8)]
names = ["hashToPoint (SHAKE 0x21 + rejection)", "unpack s2 compact->u32", "NTT fwd (VECOP)", "unpack ntth + vecMulMod + mcopy", "NTT inv (VECOP)", "normalize (pure EVM)"]
print("ok =", w[7], " total exec =", f"{g:,}")
tot = 0
for i, n in enumerate(names):
    d = w[i] - w[i+1]; tot += d
    print(f"  {n:40s} {d:>8,}")
print(f"  {'(sum of segments)':40s} {tot:>8,}")
print(f"  {'outside segments (dispatch, ABI decode, return)':40s} {g - tot:>8,}")
