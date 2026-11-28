"""ML-DSA-44 core2 parts: the repo useHintPacked (UseHint + w1 encoding, which the NVMpy core2
replaces since 0.4.1) and the batched VECOP NTTs."""
import os, sys, random
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from bench_mldsa import *

chain, gb = setup()
p = deploy(chain, artifact(f"{OUT}/ProbeParts.sol/ProbeParts.json")[0])
r = random.Random(1)
w = [[sum(r.randrange(8380417) << (64 * f) for f in range(4)) for _ in range(64)] for _ in range(4)]
dense = [r.getrandbits(256) & int("0f" * 32, 16) for _ in range(4)]
for name, masks in (("no hint", [0] * 4), ("hint on 1/4 of the coefficients", dense)):
    c, _ = call(chain, p, "hint(uint256[4],uint256[][])", ["uint256[4]", "uint256[][]"], [masks, w])
    print(f"useHintPacked, {name}: {decode(['uint256'], c.output)[0]:,}")
c, _ = call(chain, p, "ntts()", [], [])
f4, f1, i4, tab = decode(["uint256"] * 4, c.output)
print(f"VECOP NTT forward m=4 (z): {f4:,} | forward m=1 (c): {f1:,} | inverse m=4: {i4:,} | table copy: {tab:,}")
