"""ML-DSA-44 verification cut by gasleft() (ProbeMLDSA44 = repo, ProbeMLDSA44Vecop = NVMpy), KAT 0."""
import os, sys, json
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from bench_mldsa import *

SEG = ["key check + m'", "core1 (z, hints)", "SampleInBall", "core2", "mu", "final hash"]
allow_big_code()
chain, gb = setup()
x = json.load(open(f"{ED}/nvmpy_vectors/kat44.json"))["vectors"][0]
A = [bytes.fromhex(x["key"][2:]), bytes.fromhex(x["msg"][2:]), bytes.fromhex(x["sig"][2:])]
rows = {}
for name in ("ProbeMLDSA44", "ProbeMLDSA44Vecop"):
    p = deploy(chain, artifact(f"{OUT}/{name}.sol/{name}.json")[0], ["address"], [H170])
    comp, _ = call(chain, p, "segments(bytes,bytes,bytes)", ["bytes", "bytes", "bytes"], A)
    g, ok = decode(["uint256[6]", "bool"], comp.output); assert ok
    rows[name] = g
print(f"{'segment':18s} {'repo':>9s} {'NVMpy':>9s}")
for i, s in enumerate(SEG):
    print(f"{s:18s} {rows['ProbeMLDSA44'][i]:>9,} {rows['ProbeMLDSA44Vecop'][i]:>9,}")
print(f"{'sum':18s} {sum(rows['ProbeMLDSA44']):>9,} {sum(rows['ProbeMLDSA44Vecop']):>9,}")
