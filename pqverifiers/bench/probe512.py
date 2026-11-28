import sys
sys.path.insert(0, __import__("os").path.dirname(__file__))
from _paths import *
from pqbench import *
from eth_abi import decode
OUT = str(EF_OUT)
allow_big_code()
chain = new_chain()
pp = deploy(chain, artifact(f"{OUT}/ProductProbe512.sol/ProductProbe512.json")[0])
Q = 12289
for line in open(BENCH / "kat512.txt").readlines()[:3]:
    m, salt, s2, ntth = decode(["bytes", "bytes", "uint256[]", "uint256[]"], bytes.fromhex(line.strip()[2:]))
    r = [decode(["uint256", "uint256[]"], call(chain, pp, f + "(uint256[],uint256[])", ["uint256[]", "uint256[]"], [s2, ntth])[0].output) for f in ("repo", "vecop")]
    same = all((3 * Q + 6144 - ((a >> (32 * j)) & 0xffffffff)) % Q == (3 * Q + 6144 - ((b >> (32 * j)) & 0xffffffff)) % Q for a, b in zip(r[0][1], r[1][1]) for j in range(8))
    print("chain repo", r[0][0], "| vecop", r[1][0], "| same s1:", same)
