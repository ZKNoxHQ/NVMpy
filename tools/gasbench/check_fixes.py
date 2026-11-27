"""Non-régression des corrections v0.2.0 sur les vérifieurs Solidity.

- KAT NIST Falcon-512 (verify, verifyPacked) et les 5 KAT ETHFALCON acceptés ;
- signature altérée, message altéré, encodages non canoniques de s2 et de la
  clé (c -> c + q, lane >= q) rejetés par les quatre points d'entrée ;
- KAT Dilithium (runner packé v3.5) accepté ;
- gas d'exécution avec la table vecop_gas_table.go courante.

Prérequis : forge build des contrats (voir README.md) et, pour Dilithium,
`python3 scripts/extract_kat.py solidity/test/ZKNOX_dilithium_NVMpy.t.sol /tmp/dkat`.
"""
import json
import os
import nvmevm as E
from _paths import ROOT, OUT, KAT

Q = 12289
fails = []


def check(label, got, want):
    ok = got == want
    print(f"  {'ok ' if ok else 'ERR'} {label:58s} -> {got}")
    if not ok:
        fails.append(label)


def coeffs(words):
    return [(w >> (16 * j)) & 0xFFFF for w in words for j in range(16)]


def compact(cs):
    return [sum(cs[16 * w + j] << (16 * j) for j in range(16)) for w in range(len(cs) // 16)]


def packed(cs):
    return "0x" + b"".join(c.to_bytes(4, "big") for c in cs).hex()


def arr(words):
    return "[" + ",".join(map(str, words)) + "]"


def shift_small(cs, count=40):
    t, n = list(cs), 0
    for i, c in enumerate(t):
        if c <= 6144 and n < count:
            t[i], n = c + Q, n + 1
    return t


def call(chain, sig, *args):
    E.STATS.clear()
    c, g = E.call(chain, E.CONTRACT, E.calldata(sig, *args))
    return ("revert" if c.is_error else int.from_bytes(c.output[:32], "big")), g


def table_gas():
    return sum(c for c, _ in E.STATS.values()), sum(g for _, g in E.STATS.values())


V = "verify(bytes,bytes,uint256[],uint256[])"
VP = "verifyPacked(bytes,bytes,bytes,bytes)"

# ---- Falcon NIST
print("ZKNOX_falcon_NVMpy (NIST, KAT 0)")
chain = E.make_chain({E.CONTRACT: E.load_runtime(str(OUT / "ZKNOX_falcon_NVMpy.sol/ZKNOX_falcon_NVMpy.json"))})
v = json.load(open(KAT))[0]
m, s = "0x" + v["msg_hex"], "0x" + v["salt_hex"]
s2c, pkc = coeffs(v["s2"]), coeffs(v["pkc"])
r, g = call(chain, V, m, s, arr(v["s2"]), arr(v["pkc"]))
calls, tg = table_gas()
check("verify KAT", r, 1)
print(f"      gas d'exécution {g:,} ({calls} appels VECOP, table {tg:,})")
t = list(v["s2"]); t[0] ^= 1
check("verify s2 altérée", call(chain, V, m, s, arr(t), arr(v["pkc"]))[0], 0)
check("verify message altéré", call(chain, V, "0x00" + v["msg_hex"][2:], s, arr(v["s2"]), arr(v["pkc"]))[0], 0)
check("verify s2 non canonique (c -> c + q)", call(chain, V, m, s, arr(compact(shift_small(s2c))), arr(v["pkc"]))[0], 0)
pk_bad = list(pkc); pk_bad[7] += Q
check("verify clé non canonique (h_i + q)", call(chain, V, m, s, arr(v["s2"]), arr(compact(pk_bad)))[0], 0)
r, g = call(chain, VP, m, s, packed(s2c), packed(pkc))
check("verifyPacked KAT", r, 1)
print(f"      gas d'exécution {g:,}")
check("verifyPacked s2 non canonique (c -> c + q)", call(chain, VP, m, s, packed(shift_small(s2c)), packed(pkc))[0], 0)
pk_bad = list(pkc); pk_bad[3] += 2**31
check("verifyPacked clé avec lane >= q", call(chain, VP, m, s, packed(s2c), packed(pk_bad))[0], 0)


def halfmul_match(chain, w):
    c, _ = E.call(chain, E.CONTRACT, E.calldata("halfMul(uint256[],uint256[])", arr(w["s2"]), arr(w["pkc"])))
    hm = coeffs([int.from_bytes(c.output[64 + 32 * i:96 + 32 * i], "big") for i in range(32)])
    c, _ = E.call(chain, E.CONTRACT, E.calldata("halfMulPacked(bytes,bytes)", packed(coeffs(w["s2"])), packed(coeffs(w["pkc"]))))
    raw = c.output[64:64 + 2048]
    return hm == [int.from_bytes(raw[4 * i:4 * i + 4], "big") for i in range(512)]


check("halfMulPacked == halfMul (clé chargée après la NTT)", halfmul_match(chain, v), True)

# ---- ETHFALCON
print("ZKNOX_ethfalcon_NVMpy (Keccak-CTR, 5 KAT)")
chain = E.make_chain({E.CONTRACT: E.load_runtime(str(OUT / "ZKNOX_ethfalcon_NVMpy.sol/ZKNOX_ethfalcon_NVMpy.json"))})
vs = json.load(open(ROOT / "kat" / "test_vectors_all.json"))
gases = []
for w in vs:
    r, g = call(chain, V, "0x" + w["msg_hex"], "0x" + w["salt_hex"], arr(w["s2"]), arr(w["pkc"]))
    check(f"verify KAT {w['n']}", r, 1)
    gases.append(g)
print(f"      gas d'exécution moyen {sum(gases) // len(gases):,}")
w = vs[0]
check("verifyPacked KAT 0", call(chain, VP, "0x" + w["msg_hex"], "0x" + w["salt_hex"],
                                 packed(coeffs(w["s2"])), packed(coeffs(w["pkc"])))[0], 1)
check("halfMulPacked == halfMul", halfmul_match(chain, w), True)
check("verify s2 non canonique (c -> c + q)",
      call(chain, V, "0x" + w["msg_hex"], "0x" + w["salt_hex"], arr(compact(shift_small(coeffs(w["s2"])))), arr(w["pkc"]))[0], 0)

# ---- Dilithium
if os.path.exists("/tmp/dkat/pubkey_packed.hex"):
    import eth.vm.forks.shanghai.computation as SC
    import eth.vm.forks.spurious_dragon.computation as SD
    from eth._utils.address import generate_contract_address
    SC.ShanghaiComputation.validate_create_message = classmethod(lambda cls, msg: None)
    SD.EIP170_CODE_SIZE_LIMIT = 10**9
    print("ZKNOX_dilithium_NVMpy (ML-DSA-44 NIST, runner packé)")
    chain = E.make_chain({})
    vm = chain.get_vm(); st = vm.state; nonce = [0]

    def send(to, data, gas=200_000_000):
        tx = vm.create_unsigned_transaction(nonce=nonce[0], gas_price=10, gas=gas, to=to, value=0,
                                            data=data).as_signed_transaction(E.SK, chain_id=1337)
        nonce[0] += 1
        return st.apply_transaction(tx)

    def deploy(name, args=b""):
        a = generate_contract_address(E.SENDER, nonce[0])
        code = bytes.fromhex(json.load(open(OUT / f"{name}.sol/{name}.json"))["bytecode"]["object"][2:])
        assert not send(b"", code + args).is_error, name
        return a

    fwd, inv = deploy("DilithiumNTT_Fwd"), deploy("DilithiumNTT_Inv")
    dil = deploy("ZKNOX_dilithium_NVMpy", bytes(12) + fwd + bytes(12) + inv)
    run = deploy("KatRunnerDilithiumNVMpy", bytes(12) + dil)
    for sig, f in (("setPubKey(bytes)", "pubkey_packed.hex"), ("setSig(bytes)", "sig.hex"), ("setMsg(bytes)", "msg.hex")):
        assert not send(run, E.calldata(sig, open(f"/tmp/dkat/{f}").read().strip())).is_error
    E.STATS.clear()
    c = send(run, E.calldata("runVerify()"), gas=100_000_000)
    calls, tg = table_gas()
    check("runVerify KAT", "revert" if c.is_error else int.from_bytes(c.output[:32], "big"), 1)
    print(f"      gas d'exécution {c.get_gas_used():,} ({calls} appels VECOP, table {tg:,})")

print("\n" + ("TOUT EST BON" if not fails else f"{len(fails)} ÉCHEC(S) : {fails}"))
raise SystemExit(1 if fails else 0)
