#!/usr/bin/env python3
"""
ntt_numpy_crosscheck.py — Verify that the numpy NTT and the precompile NTT
produce identical outputs on all inputs.

The numpy NTT uses standard numpy operations:
    reshape, np.repeat, np.stack, array slicing, modular arithmetic.

The precompile NTT uses the 6 NVMpy ops:
    ADD, SUB, MUL, REPEAT, RESHAPE, STACK.

Both must be bit-exact on every element.
"""
import numpy as np
import random
import sys
sys.path.insert(0, ".")
from ntt_reference import (
    ntt_forward as ntt_fwd_precompile,
    ntt_inverse as ntt_inv_precompile,
    Q, N, PSI_REV, INV_PSI_REV, N_INV,
)


def ntt_fwd_numpy(a):
    """Forward NTT using standard numpy operations."""
    data = np.array(a, dtype=np.int64)
    for layer in range(9):
        s = 8 - layer
        m = 1 << (s + 1)
        half = m >> 1
        groups = N // m

        mat = data.reshape(groups, m)
        lo = mat[:, :half].copy()
        hi = mat[:, half:].copy()

        omegas = np.array(PSI_REV[groups:2*groups], dtype=np.int64)
        t = hi * np.repeat(omegas, half).reshape(groups, half) % Q

        new_lo = (lo + t) % Q
        new_hi = (lo - t + Q) % Q

        data = np.stack([new_lo, new_hi], axis=1).reshape(N)

    return data.tolist()


def ntt_inv_numpy(data_in):
    """Inverse NTT using standard numpy operations."""
    data = np.array(data_in, dtype=np.int64)
    for s in range(9):
        m = 1 << (s + 1)
        half = m >> 1
        groups = N // m

        mat = data.reshape(groups, 2, half)
        lo = mat[:, 0, :].copy()
        hi = mat[:, 1, :].copy()

        sums  = (lo + hi) % Q
        diffs = (lo - hi + Q) % Q

        merged = np.stack([sums, diffs], axis=1).reshape(N).reshape(groups, m)

        omegas = np.array(INV_PSI_REV[groups:2*groups], dtype=np.int64)
        merged[:, half:] = merged[:, half:] * np.repeat(omegas, half).reshape(groups, half) % Q

        data = merged.reshape(N)

    return (data * N_INV % Q).tolist()


if __name__ == "__main__":
    print("═══ Numpy NTT vs Precompile NTT ═══")

    ok = True
    print("  Forward (10 seeds)... ", end="", flush=True)
    for seed in range(10):
        rng = random.Random(seed)
        poly = [rng.randint(0, Q-1) for _ in range(N)]
        np_out = ntt_fwd_numpy(poly)
        pc_out = ntt_fwd_precompile(poly)
        if np_out != pc_out:
            diffs = [i for i in range(N) if np_out[i] != pc_out[i]]
            print(f"FAIL seed={seed}, {len(diffs)} diffs, first at [{diffs[0]}]")
            ok = False
            break
    else:
        print("PASS")

    print("  Inverse (10 seeds)... ", end="", flush=True)
    for seed in range(10):
        rng = random.Random(seed)
        poly = [rng.randint(0, Q-1) for _ in range(N)]
        fwd = ntt_fwd_precompile(poly)
        np_out = ntt_inv_numpy(fwd)
        pc_out = ntt_inv_precompile(fwd)
        if np_out != pc_out:
            diffs = [i for i in range(N) if np_out[i] != pc_out[i]]
            print(f"FAIL seed={seed}, {len(diffs)} diffs, first at [{diffs[0]}]")
            ok = False
            break
    else:
        print("PASS")

    print("  Numpy roundtrip (10 seeds)... ", end="", flush=True)
    for seed in range(10):
        rng = random.Random(seed)
        poly = [rng.randint(0, Q-1) for _ in range(N)]
        rec = ntt_inv_numpy(ntt_fwd_numpy(poly))
        if rec != poly:
            print(f"FAIL seed={seed}")
            ok = False
            break
    else:
        print("PASS")

    print("  Zero... ", end="", flush=True)
    if all(v == 0 for v in ntt_fwd_numpy([0]*N)):
        print("PASS")
    else:
        print("FAIL"); ok = False

    print("  Linearity (5 seeds)... ", end="", flush=True)
    for seed in range(5):
        rng = random.Random(seed)
        a = [rng.randint(0, Q-1) for _ in range(N)]
        b = [rng.randint(0, Q-1) for _ in range(N)]
        ntt_ab = ntt_fwd_numpy([(a[i]+b[i])%Q for i in range(N)])
        ntt_a = ntt_fwd_numpy(a)
        ntt_b = ntt_fwd_numpy(b)
        if ntt_ab != [(ntt_a[i]+ntt_b[i])%Q for i in range(N)]:
            print(f"FAIL seed={seed}"); ok = False; break
    else:
        print("PASS")

    print("  Scaling (NTT(c*a) == c*NTT(a))... ", end="", flush=True)
    rng = random.Random(42)
    a = [rng.randint(0, Q-1) for _ in range(N)]
    c = 42
    ntt_ca = ntt_fwd_numpy([(c*x)%Q for x in a])
    c_ntt_a = [(c*x)%Q for x in ntt_fwd_numpy(a)]
    if ntt_ca == c_ntt_a:
        print("PASS")
    else:
        print("FAIL"); ok = False

    print("  Range... ", end="", flush=True)
    for seed in range(10):
        rng = random.Random(seed)
        poly = [rng.randint(0, Q-1) for _ in range(N)]
        r = ntt_fwd_numpy(poly)
        if not all(0 <= v < Q for v in r):
            print(f"FAIL seed={seed}"); ok = False; break
    else:
        print("PASS")

    print("  Identity (a * [1,0,...] == a)... ", end="", flush=True)
    rng = random.Random(42)
    a = [rng.randint(0, Q-1) for _ in range(N)]
    Na = ntt_fwd_numpy(a)
    Nb = ntt_fwd_numpy([1]+[0]*(N-1))
    Nc = [(Na[i]*Nb[i])%Q for i in range(N)]
    if ntt_inv_numpy(Nc) == a:
        print("PASS")
    else:
        print("FAIL"); ok = False

    if ok:
        print("═══ All PASS ═══")
    else:
        sys.exit(1)
