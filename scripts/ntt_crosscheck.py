#!/usr/bin/env python3
"""Cross-check of the VECOP NTT (FalconNTT_Packed) against the pure Yul NTT
(FalconNTT_Yul), used by rebuild_and_test.sh and run_packed.sh.

Also used by test_opcode.sh to feed an NTT output back into cast.

The two contracts return the same evaluations in a different order: pure Yul
in bit-reversed order, Packed in the lane layout of the VECOP butterflies. The
order is read on NTT(X), whose 512 values are distinct, then checked on a
second polynomial.

  fwd FX_P FX_Y FA_P FA_Y B   check FA_P[i] == FA_Y[pi(i)] and print B moved
                              to the Yul order (input of nttInvYul)
  eq  U V                     exit 0 if both arrays are equal
  list U                      print U as a comma-separated list (cast input)

Arrays are passed as printed by `cast call` ("[1, 2, 12287 [1.228e4], ...]")
or as a comma-separated list. Exit code 1 on mismatch, 2 on a call error.
"""
import re
import sys

N = 512


def parse(s):
    if "ERROR" in s or "revert" in s.lower():
        sys.exit(2)
    s = re.sub(r"\[[0-9.]+e[0-9]+\]", "", s)
    v = [int(t) for t in re.findall(r"\d+", s)]
    if len(v) != N:
        sys.exit(2)
    return v


def main():
    mode = sys.argv[1]
    if mode == "eq":
        sys.exit(0 if parse(sys.argv[2]) == parse(sys.argv[3]) else 1)
    if mode == "list":
        print(",".join(map(str, parse(sys.argv[2]))))
        return
    if mode != "fwd":
        sys.exit(2)
    fx_p, fx_y, fa_p, fa_y, b = (parse(a) for a in sys.argv[2:7])
    pos = {v: j for j, v in enumerate(fx_y)}
    if len(pos) != N or sorted(fx_p) != sorted(fx_y):
        sys.exit(1)
    pi = [pos[v] for v in fx_p]
    if any(fa_p[i] != fa_y[pi[i]] for i in range(N)):
        sys.exit(1)
    by = [0] * N
    for i in range(N):
        by[pi[i]] = b[i]
    print(",".join(map(str, by)))


if __name__ == "__main__":
    main()
