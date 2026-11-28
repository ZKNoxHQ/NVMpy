"""py-evm harness with the NVMpy precompiles (VECOP 0x20, SHAKE-256 0x21).

Semantics and gas mirror precompile/contracts_vecop.go (pure Go kernel, v0.2.0
validation rules), precompile/vecop_gas_table.go (read at import) and
shake/contracts_shake.go of ZKNoxHQ/NVMpy.
"""
import hashlib
import subprocess
import json

from eth import constants
from eth.chains.base import MiningChain
from eth.db.atomic import AtomicDB
from eth.vm.forks.prague import PragueVM
from eth.vm.forks.prague.computation import PragueComputation
from eth.vm.forks.prague.state import PragueState
from eth.exceptions import VMError
from eth_keys import keys
from eth_utils import to_wei
from eth._utils.address import force_bytes_to_address

# ---------------------------------------------------------------- VECOP
# Mirror of precompile/contracts_vecop.go (v0.2.0): validation, pure Go kernel,
# gas table precompile/vecop_gas_table.go (read from the file).
import re as _re
from pathlib import Path as _Path

FLAG2OP = {0x2B: 0, 0x2D: 1, 0x2A: 2, 0x2E: 3, 0x50: 4, 0x57: 5, 0x52: 6, 0x48: 7, 0x54: 8}
OPNAME = ["ADD", "SUB", "MUL", "DOT", "PERMUTE", "WHERE", "REPEAT", "RESHAPE", "STACK"]
MAX_LOG_N = 16
INVALID_GAS = 50


def _load_table():
    src = (_Path(__file__).resolve().parents[2] / "precompile" / "vecop_gas_table.go").read_text()
    rows = [[int(x) for x in r.split(",")] for r in _re.findall(r"\{([\d, ]+)\}", src)]
    assert len(rows) == 9 and all(len(r) == 11 for r in rows), "vecop_gas_table.go: expected [9][11]"
    return rows


GAS_TABLE = _load_table()


def vecop_shape(inp):
    if len(inp) < 96 or (len(inp) - 96) % 8:
        return None
    N = (len(inp) - 96) // 8
    if N == 0 or N > 1 << MAX_LOG_N or N & (N - 1):
        return None
    return N, N.bit_length() - 1


def vecop_op(inp):
    if any(inp[:31]):
        return None
    return FLAG2OP.get(inp[31])


def vecop_lookup(op, N):
    logN = (N - 1).bit_length()
    if logN <= 10:
        return GAS_TABLE[op][logN]
    return GAS_TABLE[op][10] * ((N + 1023) >> 10)


def vecop_required_gas(inp):
    sh, op = vecop_shape(inp), (vecop_op(inp) if len(inp) >= 32 else None)
    if sh is None or op is None:
        return INVALID_GAS
    return vecop_lookup(op, sh[0])


STATS = {}  # (op, N) -> [calls, gas]


def _word32(w):
    return int.from_bytes(w[28:32], "big") if not any(w[:28]) else None


def vecop_run(inp):
    sh = vecop_shape(inp)
    if sh is None:
        raise ValueError("shape")
    N, logN = sh
    op = vecop_op(inp)
    if op is None:
        raise ValueError("op")
    inbit = _word32(inp[64:96])
    if inbit is None or inbit > logN:
        raise ValueError("inBit")
    mask = None
    if op == 5:
        mask, mod = inp[32:64], 0
    else:
        mod = _word32(inp[32:64])
        if mod is None:
            raise ValueError("param")
        if op == 4 and mod:
            raise ValueError("permute mod")
    x = [int.from_bytes(inp[96 + 4 * i:100 + 4 * i], "big") for i in range(2 * N)]
    if inbit == logN:
        A, B = x[:N], x[N:]
    else:
        A = [x[i] for i in range(2 * N) if not (i >> inbit) & 1]
        B = [x[i] for i in range(2 * N) if (i >> inbit) & 1]
    C = [0] * N
    if op == 5:
        for j in range(N):
            bi, bt = (j % 256) // 8, 7 - (j % 8)
            C[j] = B[j] if (mask[bi] >> bt) & 1 else A[j]
    elif op == 6:
        K = mod if 1 <= mod <= N else N
        C = [A[(j * K) // N] for j in range(N)]
    elif op == 7:
        K = mod if (2 <= mod <= N and N % mod == 0) else N
        cols = N // K
        C = [A[(j % K) * cols + (j // K)] for j in range(N)]
    elif op == 8:
        K, block = mod & 0xFFFF, mod >> 16
        if K < 2 or block < 1 or N % (K * block):
            K, block = 2, 1
        part = N // K
        C = [A[((j // block) % K) * part + (j // (K * block)) * block + (j % block)] for j in range(N)]
    elif op == 4:
        C = [B[A[j]] if A[j] < N else 0 for j in range(N)]
    elif op == 3:
        s = sum(a * b for a, b in zip(A, B))
        C[0] = s % mod if mod else s & 0xFFFFFFFF
    else:
        M = mod if mod else 1 << 32
        f = {0: lambda a, b: a + b, 1: lambda a, b: a - b, 2: lambda a, b: a * b}[op]
        C = [f(a, b) % M for a, b in zip(A, B)]
    s = STATS.setdefault((OPNAME[op], N), [0, 0])
    s[0] += 1
    s[1] += vecop_required_gas(inp)
    return b"".join(c.to_bytes(4, "big") for c in C)


def vecop_precompile(computation):
    inp = computation.msg.data_as_bytes
    computation.consume_gas(vecop_required_gas(inp), reason="VECOP")
    try:
        computation.output = vecop_run(inp)
    except ValueError as e:
        raise VMError(str(e))
    return computation


# ---------------------------------------------------------------- SHAKE
SHAKE_STATS = [0, 0]


def shake_required_gas(inp):
    if len(inp) < 64:
        return 60
    out_len = min(int.from_bytes(inp[32:64], "big"), 65536)
    data_len = len(inp) - 64
    return 60 + ((data_len + 31) // 32 + (out_len + 31) // 32) * 12


def shake_precompile(computation):
    inp = computation.msg.data_as_bytes
    g = shake_required_gas(inp)
    computation.consume_gas(g, reason="SHAKE")
    if len(inp) < 64:
        raise VMError("short")
    mode = int.from_bytes(inp[0:32], "big")
    out_len = int.from_bytes(inp[32:64], "big")
    if mode != 256 or out_len == 0 or out_len > 65536:
        raise VMError("bad")
    SHAKE_STATS[0] += 1
    SHAKE_STATS[1] += g
    computation.output = hashlib.shake_256(inp[64:]).digest(out_len)
    return computation


# ---------------------------------------------------------------- VM
EXTRA = {
    force_bytes_to_address(b"\x20"): vecop_precompile,
    force_bytes_to_address(b"\x21"): shake_precompile,
}


class NVMComputation(PragueComputation):
    _precompiles = {**PragueComputation._precompiles, **EXTRA}


class NVMState(PragueState):
    computation_class = NVMComputation


class NVMVM(PragueVM):
    _state_class = NVMState


SK = keys.PrivateKey(b"\x01" * 32)
SENDER = SK.public_key.to_canonical_address()
CONTRACT = bytes.fromhex("00000000000000000000000000000000c0ffee01")


def make_chain(code_by_addr, vm_class=NVMVM):
    genesis_params = {
        "coinbase": constants.ZERO_ADDRESS,
        "difficulty": 0,
        "gas_limit": 2_000_000_000,
        "timestamp": 1_700_000_000,
        "extra_data": b"",
        "nonce": b"\x00" * 8,
        "mix_hash": constants.ZERO_HASH32,
        "base_fee_per_gas": 1,
    }
    state = {SENDER: {"balance": to_wei(1000, "ether"), "nonce": 0, "code": b"", "storage": {}}}
    for a, c in code_by_addr.items():
        state[a] = {"balance": 0, "nonce": 1, "code": c, "storage": {}}
    klass = MiningChain.configure(__name__ + "Chain", vm_configuration=((0, vm_class),), chain_id=1337)
    return klass.from_genesis(AtomicDB(), genesis_params, state)


def calldata(sig, *args):
    out = subprocess.check_output(["cast", "calldata", sig, *args], text=True).strip()
    return bytes.fromhex(out[2:])


def call(chain, to, data, gas=1_500_000_000):
    """Execute as a transaction; returns (computation, execution_gas)."""
    vm = chain.get_vm()
    nonce = vm.state.get_nonce(SENDER)
    tx = vm.create_unsigned_transaction(
        nonce=nonce, gas_price=10, gas=gas, to=to, value=0, data=data
    ).as_signed_transaction(SK, chain_id=1337)
    state = vm.state
    snapshot = state.snapshot()
    comp = state.apply_transaction(tx)
    state.revert(snapshot)
    return comp, comp.get_gas_used()


def intrinsic(data):
    return 21000 + sum(16 if b else 4 for b in data)


def load_runtime(path):
    return bytes.fromhex(json.load(open(path))["deployedBytecode"]["object"][2:])
