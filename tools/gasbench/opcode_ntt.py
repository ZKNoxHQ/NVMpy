#!/usr/bin/env python3
"""NTT-512 Falcon with the VECOP opcode (0x4c) against the precompile version.

Compiles opcode/solidity/FalconNTT_{Fwd,Inv}_Opcode.yul (solc, same flags as
scripts/test_opcode.sh), runs them on the harness with 0x4c, checks that the
outputs equal FalconNTT_Fwd / FalconNTT_Inv (precompile 0x20) bit for bit, and
prints the gas of both paths (gasNttForward / gasNttInverse, measured inside
the contracts with gas()).

  python3 opcode_ntt.py [--solc solc]
"""
import argparse
import re
import subprocess

from eth import constants
from eth._utils.address import generate_contract_address
from eth_abi import decode

import nvmevm
from nvmevm import SENDER, SK, call, calldata, load_runtime, make_chain
from nvmevm_opcode import NVMOpcodeVM
from _paths import OUT, ROOT

Q = 12289


def yul_bin(solc, path):
    out = subprocess.check_output(
        [solc, "--strict-assembly", "--optimize", "--evm-version", "cancun", str(path)], text=True)
    m = re.search(r"Binary representation:\s*\n([0-9a-f]+)", out)
    return bytes.fromhex(m.group(1))


def deploy(chain, initcode):
    vm = chain.get_vm()
    nonce = vm.state.get_nonce(SENDER)
    tx = vm.create_unsigned_transaction(
        nonce=nonce, gas_price=10, gas=30_000_000, to=constants.CREATE_CONTRACT_ADDRESS,
        value=0, data=initcode).as_signed_transaction(SK, chain_id=1337)
    _, _, comp = chain.apply_transaction(tx)
    assert not comp.is_error, comp.error
    return generate_contract_address(SENDER, nonce)


def arr(chain, addr, sig, v):
    comp, _ = call(chain, addr, calldata(sig, "[" + ",".join(map(str, v)) + "]"))
    assert not comp.is_error, (sig, comp.error)
    return list(decode(["uint256[]"], comp.output)[0])


def gas(chain, addr, sig):
    comp, _ = call(chain, addr, calldata(sig))
    assert not comp.is_error, (sig, comp.error)
    return decode(["uint256"], comp.output)[0]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--solc", default="solc")
    a = ap.parse_args()

    p_fwd = bytes.fromhex("00000000000000000000000000000000000a0001")
    p_inv = bytes.fromhex("00000000000000000000000000000000000a0002")
    chain = make_chain({p_fwd: load_runtime(OUT / "FalconNTT_Fwd.sol/FalconNTT_Fwd.json"),
                        p_inv: load_runtime(OUT / "FalconNTT_Inv.sol/FalconNTT_Inv.json")},
                       vm_class=NVMOpcodeVM)
    ydir = ROOT / "opcode" / "solidity"
    o_fwd = deploy(chain, yul_bin(a.solc, ydir / "FalconNTT_Fwd_Opcode.yul"))
    o_inv = deploy(chain, yul_bin(a.solc, ydir / "FalconNTT_Inv_Opcode.yul"))

    polys = [[(i * 37 + 5) % Q for i in range(512)],
             [1 if i == 1 else 0 for i in range(512)],
             [(i * i * 7919 + 3) % Q for i in range(512)]]
    ok = True
    for v in polys:
        fp, fo = arr(chain, p_fwd, "nttForward(uint256[])", v), arr(chain, o_fwd, "nttForward(uint256[])", v)
        ip, io = arr(chain, p_inv, "nttInverse(uint256[])", v), arr(chain, o_inv, "nttInverse(uint256[])", v)
        rt = arr(chain, o_inv, "nttInverse(uint256[])", fo)
        ok &= fp == fo and ip == io and rt == v
    print("opcode == precompile (fwd, inv), opcode roundtrip :", "OK" if ok else "MISMATCH")

    nvmevm.STATS.clear()
    rows = [("NTT-512 forward", gas(chain, p_fwd, "gasNttForward()"), gas(chain, o_fwd, "gasNttForward()")),
            ("NTT-512 inverse", gas(chain, p_inv, "gasNttInverse()"), gas(chain, o_inv, "gasNttInverse()"))]
    print(f"{'':18s} {'precompile':>11s} {'opcode':>8s}")
    for name, gp, go in rows:
        print(f"{name:18s} {gp:11d} {go:8d}")
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
