"""VECOP as the native opcode 0x4c on top of the nvmevm harness.

Mirror of opcode/instructions_vecop.go (v0.3.0):
  stack (top first) inOffset, inLen, outOffset, inBit, op, mod -> 0 ok / 1 error
  gas = memory expansion of [inOffset, inLen) and [outOffset, inLen/2)
        + VecopLookupGas(op, N) when inLen is a valid shape and op < 9,
          vecOpInvalidGas (50) otherwise
Validation and arithmetic go through vecop_run (same rules as the precompile,
the Go opcode tests check that both paths agree).
"""
from eth.vm.opcode import as_opcode

from nvmevm import NVMComputation, NVMState, NVMVM, vecop_lookup, vecop_run

OP_FLAG = b"+-*.PWRHT"   # opcode index -> precompile op flag
INVALID_GAS = 50
MAX_N = 1 << 16


def _shape(in_len):
    if in_len == 0 or in_len % 8:
        return None
    n = in_len // 8
    if n > MAX_N or n & (n - 1):
        return None
    return n


def vecop_opcode(computation):
    in_off, in_len, out_off, in_bit, op, mod = computation.stack_pop_ints(6)
    out_len = in_len // 2
    computation.extend_memory(in_off, in_len)
    computation.extend_memory(out_off, out_len)
    n = _shape(in_len)
    computation.consume_gas(vecop_lookup(op, n) if n and op < 9 else INVALID_GAS, "VECOP")
    if n is None or op >= 9:
        computation.stack_push_int(1)
        return
    header = (OP_FLAG[op]).to_bytes(32, "big") + mod.to_bytes(32, "big") + in_bit.to_bytes(32, "big")
    try:
        out = vecop_run(header + computation.memory_read_bytes(in_off, in_len))
    except ValueError:
        computation.stack_push_int(1)
        return
    computation.memory_write(out_off, out_len, out)
    computation.stack_push_int(0)


class NVMOpcodeComputation(NVMComputation):
    opcodes = {**NVMComputation.opcodes,
               0x4C: as_opcode(logic_fn=vecop_opcode, mnemonic="VECOP", gas_cost=0)}


class NVMOpcodeState(NVMState):
    computation_class = NVMOpcodeComputation


class NVMOpcodeVM(NVMVM):
    _state_class = NVMOpcodeState
