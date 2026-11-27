"""Fuzz différentiel : miroir Python du noyau Go (nvmevm.py, règles v0.2.0)
contre le noyau C/AVX2 vecop_simple (precompile/precompile_fast.c), compilé à
la volée. Entrées valides : tous les ops sauf WHERE, N = 2^0..2^10, tout inBit
<= log2 N, modules adverses, lanes non réduites. Entrées invalides : le noyau C
doit renvoyer un code d'erreur sans toucher à la mémoire.
"""
import ctypes
import os
import random
import subprocess
import tempfile

import nvmevm as E
from _paths import ROOT

so = os.path.join(tempfile.mkdtemp(), "libvecop.so")
subprocess.check_call(["gcc", "-O3", "-mavx2", "-shared", "-fPIC", "-w", "-o", so,
                       str(ROOT / "precompile" / "precompile_fast.c")])
lib = ctypes.CDLL(so)
lib.vecop_simple.restype = ctypes.c_int
lib.vecop_simple.argtypes = [ctypes.POINTER(ctypes.c_uint32), ctypes.POINTER(ctypes.c_uint32),
                             ctypes.c_size_t, ctypes.c_uint32, ctypes.c_int, ctypes.c_uint32]
FLAG = {0: 0x2B, 1: 0x2D, 2: 0x2A, 3: 0x2E, 4: 0x50, 6: 0x52, 7: 0x48, 8: 0x54}
MODS = [0, 1, 2, 3, 12289, 8380417, 998244353, 2**31 - 1, 2**32 - 5, 2**32 - 1]


def c_run(x, N, inbit, op, mod):
    a = (ctypes.c_uint32 * len(x))(*x)
    o = (ctypes.c_uint32 * max(N, 1))()
    rc = lib.vecop_simple(a, o, N, inbit, op, mod)
    return rc, list(o)[:N]


def py_run(x, N, inbit, op, mod):
    inp = (bytes(31) + bytes([FLAG[op]]) + mod.to_bytes(32, "big") + inbit.to_bytes(32, "big")
           + b"".join(v.to_bytes(4, "big") for v in x))
    out = E.vecop_run(inp)
    return [int.from_bytes(out[4 * i:4 * i + 4], "big") for i in range(N)]


rng = random.Random(1)
same = 0
for _ in range(6000):
    logN = rng.randrange(11)
    N = 1 << logN
    op = rng.choice(list(FLAG))
    if op == 4:
        mod = 0
    elif op in (6, 7):
        mod = rng.randrange(N + 3)
    elif op == 8:
        mod = rng.randrange(6) | ((1 << rng.randrange(logN + 1)) << 16)
    else:
        mod = rng.choice(MODS) if rng.random() < 0.75 else rng.randrange(2**32)
    inbit = rng.randrange(logN + 1)
    x = [rng.randrange(2**32) for _ in range(2 * N)]
    if op == 4:
        x = [rng.randrange(N + 2) if i < N else v for i, v in enumerate(x)]
    rc, c = c_run(x, N, inbit, op, mod)
    if rc != 0 or c != py_run(x, N, inbit, op, mod):
        raise SystemExit(f"MISMATCH op={E.OPNAME[op]} N={N} inBit={inbit} mod={mod} rc={rc}")
    same += 1
print(f"entrées valides : {same} cas identiques (Python/Go contre C/AVX2)")

bad = [(600, 8, 0), (500, 3, 0), (512, 10, 0), (3, 0, 0), (0, 0, 0), (512, 9, 5)]
for N, inbit, op in bad:
    rc, _ = c_run([0] * (2 * max(N, 1)), N, inbit, op, 12289)
    assert rc < 0, (N, inbit, op, rc)
print(f"entrées invalides : {len(bad)} rejetées par le noyau C (code < 0)")
