import sys, os, json, secrets, random
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from _paths import EF_OUT
import nvmevm
from nvmevm import make_chain, call
M = bytes.fromhex("00000000000000000000000000000000000c0c01")
code = bytes.fromhex(json.load(open(EF_OUT / "VecopMock.sol" / "VecopMock.json"))["deployedBytecode"]["object"][2:])
ch = make_chain({M: code})
FL = b"+-*.PWRHT"
r = random.Random(7)
bad = ok = 0
for t in range(1500):
    logn = r.randrange(0, 9); n = 1 << logn
    op = r.randrange(9)
    if op == 5: mod = r.getrandbits(256)
    elif op == 4: mod = 0
    elif op in (6, 7, 8): mod = r.choice([r.randrange(0, n + 2), r.randrange(2, 5) | (r.randrange(0, n + 1) << 16), r.getrandbits(32)])
    else: mod = r.choice([0, 1, 12289, 8380417, (1 << 32) - 5, r.getrandbits(32)])
    ib = r.randrange(0, logn + 1)
    if op == 4:
        lanes = [r.randrange(0, n + 3) for _ in range(n)] + [r.getrandbits(32) for _ in range(n)]
        lanes = [lanes[i] for i in range(2 * n)]
    else:
        lanes = [r.getrandbits(32) for _ in range(2 * n)]
    if op == 4 and ib != logn:
        # indices are the A lanes after the gather: keep them small everywhere
        lanes = [r.randrange(0, n + 3) for _ in range(2 * n)]
    inp = FL[op].to_bytes(32, "big") + mod.to_bytes(32, "big") + ib.to_bytes(32, "big") + b"".join(x.to_bytes(4, "big") for x in lanes)
    want = nvmevm.vecop_run(inp)
    c, _ = call(ch, M, inp)
    if c.is_error or c.output != want:
        bad += 1; print("MISMATCH", op, n, ib, mod); break
    ok += 1
# invalid inputs must revert
inv = [b"\x00" * 95, FL[0].to_bytes(32, "big") + (0).to_bytes(32, "big") + (0).to_bytes(32, "big") + b"\x00" * 24,
       FL[0].to_bytes(32, "big") + (0).to_bytes(32, "big") + (3).to_bytes(32, "big") + b"\x00" * 32,
       (0x2b | 1 << 8).to_bytes(32, "big") + (0).to_bytes(32, "big") + (0).to_bytes(32, "big") + b"\x00" * 8,
       FL[0].to_bytes(32, "big") + (1 << 32).to_bytes(32, "big") + (0).to_bytes(32, "big") + b"\x00" * 8,
       FL[4].to_bytes(32, "big") + (1).to_bytes(32, "big") + (0).to_bytes(32, "big") + b"\x00" * 8]
rev = sum(call(ch, M, x)[0].is_error for x in inv)
print("random cases ok:", ok, "mismatch:", bad, "| invalid reverted:", rev, "/", len(inv))
