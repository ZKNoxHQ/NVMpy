import json
import sys
import nvmevm as E

from _paths import ROOT, OUT, KAT
code = E.load_runtime(str(OUT / "ZKNOX_falcon_NVMpy.sol/ZKNOX_falcon_NVMpy.json"))
chain = E.make_chain({E.CONTRACT: code})
v = json.load(open(KAT))[0]
s2 = "[" + ",".join(map(str, v["s2"])) + "]"
pk = "[" + ",".join(map(str, v["pkc"])) + "]"
msg, salt = "0x" + v["msg_hex"], "0x" + v["salt_hex"]

def run(label, sig, *args, ret_gas=False):
    E.STATS.clear(); E.SHAKE_STATS[:] = [0, 0]
    data = E.calldata(sig, *args)
    comp, g = E.call(chain, E.CONTRACT, data)
    if comp.is_error:
        print(label, "ERROR", comp.error); return None
    out = int.from_bytes(comp.output[:32], "big")
    pc = sum(c for c, _ in E.STATS.values())
    pg = sum(x for _, x in E.STATS.values())
    print(f"{label:34s} exec={g:>9,}  ret={out:<8} vecop_calls={pc:3d} vecop_gas={pg:6,} shake_calls={E.SHAKE_STATS[0]} shake_gas={E.SHAKE_STATS[1]} calldata={len(data)}B intrinsic={E.intrinsic(data):,}")
    return g, out

run("verify", "verify(bytes,bytes,uint256[],uint256[])", msg, salt, s2, pk)
for k, val in sorted(E.STATS.items()):
    pass
run("gasHashToPoint (kernel)", "gasHashToPoint(bytes,bytes)", salt, msg)
run("gasHalfMulKernel", "gasHalfMulKernel(uint256[],uint256[])", s2, pk)
run("gasNttFwdPacked", "gasNttFwdPacked()")
run("gasNttInvPacked", "gasNttInvPacked()")
run("gasVecMulModPacked", "gasVecMulModPacked()")
# per-op breakdown for one verify
E.STATS.clear()
data = E.calldata("verify(bytes,bytes,uint256[],uint256[])", msg, salt, s2, pk)
E.call(chain, E.CONTRACT, data)
print("\nVECOP calls in one verify:")
for (op, N), (c, gsum) in sorted(E.STATS.items()):
    print(f"  {op:8s} N={N:4d} calls={c:3d} table_gas={gsum:6,}")
