"""Encodage non canonique de s2 (rejeté depuis la v0.2.0, accepté avant).

Un coefficient c <= 6144 remplacé par c + q (toujours < 2^16) laisse la norme
centrée inchangée (le carré de 12289 - (c + q) modulo 2^256 vaut c^2) et le
produit inchangé (réduit mod q par VECOP) : une seconde signature valide pour
le même message. ETHFALCON main rejette ces coefficients depuis l'audit du
2026-11-16.
"""
import json
import nvmevm as E
from _paths import OUT, KAT

Q = 12289
code = E.load_runtime(str(OUT / "ZKNOX_falcon_NVMpy.sol/ZKNOX_falcon_NVMpy.json"))
chain = E.make_chain({E.CONTRACT: code})
v = json.load(open(KAT))[0]
pk = "[" + ",".join(map(str, v["pkc"])) + "]"


def verify(s2w, msg=v["msg_hex"]):
    d = E.calldata("verify(bytes,bytes,uint256[],uint256[])", "0x" + msg, "0x" + v["salt_hex"],
                   "[" + ",".join(map(str, s2w)) + "]", pk)
    c, _ = E.call(chain, E.CONTRACT, d)
    return "revert" if c.is_error else int.from_bytes(c.output[:32], "big")


def shifted(s2, pred, count=40):
    t, n = list(s2), 0
    for w in range(32):
        for j in range(16):
            c = (t[w] >> (16 * j)) & 0xFFFF
            if pred(c) and c + Q < 1 << 16 and n < count:
                t[w] += Q << (16 * j)
                n += 1
    return t, n


s2 = list(v["s2"])
print("signature KAT                    ->", verify(s2), "(attendu 1)")
t = s2[:]; t[0] ^= 1
print("s2 modifiée d'un bit             ->", verify(t), "(attendu 0)")
print("message modifié                  ->", verify(s2, "00" + v["msg_hex"][2:]), "(attendu 0)")
t, n = shifted(s2, lambda c: c <= 6144)
print(f"c -> c + q sur {n} coeffs <= q/2   ->", verify(t), "(attendu 0 depuis la v0.2.0)")
