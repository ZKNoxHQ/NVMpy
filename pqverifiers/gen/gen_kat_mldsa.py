"""NIST KAT (PQCsignKAT_Dilithium{2,3,5}.rsp) -> flat expanded keys of ZKNOX_dilithium{,65,87}
(k*l polynomials of A then k of t1*2^d in NTT form, each [32][32 words], then tr), messages,
signatures (empty context).

Usage: gen_kat_mldsa.py 44|65|87 COUNT OUT.json   (run by setup.sh, from build/ethdilithium)
"""
import sys, json
sys.path.insert(0, str(__import__("pathlib").Path(__file__).resolve().parents[1] / "bench"))
from _paths import ED  # noqa: E402
sys.path.insert(0, str(ED / "pythonref"))
from dilithium_py.dilithium.default_parameters import Dilithium2, Dilithium3, Dilithium5
from dilithium_py.shake.shake_wrapper import shake128, shake256

P = {"44": (Dilithium2, "pythonref/assets/PQCsignKAT_Dilithium2.rsp"),
     "65": (Dilithium3, "test/KAT/PQCsignKAT_Dilithium3.rsp"),
     "87": (Dilithium5, "test/KAT/PQCsignKAT_Dilithium5.rsp")}


def expand(D, pk):
    rho, t1 = D._unpack_pk(pk)
    A = D._expand_matrix_from_seed(rho, _xof=shake128).compact_256(32)
    tr = D._h(pk, 64, _xof=shake256)
    t1c = [row[0] for row in t1.scale(1 << D.d).to_ntt().compact_256(32)]
    polys = [A[i][j] for i in range(D.k) for j in range(D.l)] + t1c
    out = bytearray()
    for poly in polys:
        out += (32).to_bytes(32, "big")
        for w in poly:
            out += int(w).to_bytes(32, "big")
    out += (64).to_bytes(32, "big") + tr
    return bytes(out)


lvl, n = sys.argv[1], int(sys.argv[2])
D, path = P[lvl]
vecs = []; cur = {}
for line in open(ED / path):
    line = line.strip()
    if " = " in line:
        k, v = line.split(" = "); cur[k] = v
        if k == "sm":
            mlen = int(cur["mlen"]); sm = bytes.fromhex(cur["sm"])
            vecs.append({"count": int(cur["count"]), "key": "0x" + expand(D, bytes.fromhex(cur["pk"])).hex(),
                         "msg": "0x" + sm[len(sm) - mlen:].hex(), "sig": "0x" + sm[:len(sm) - mlen].hex()})
            cur = {}
            if len(vecs) >= n: break
json.dump({"count": len(vecs), "vectors": vecs}, open(sys.argv[3], "w"))
print(lvl, len(vecs), "vectors, key", (len(vecs[0]["key"]) - 2) // 2, "sig", (len(vecs[0]["sig"]) - 2) // 2)
