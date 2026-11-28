// instructions_vecop.go -- VECOP opcode (0x4c) EVM handler
// Spec: 6 stack items, output N (not 2N).
//
// Stack (6 pops, 1 push):
//   inOffset | inLen | outOffset | inBit | op | mod
//
// ops: 0=ADD 1=SUB 2=MUL 3=DOT 4=PERMUTE 5=WHERE 6=REPEAT 7=RESHAPE 8=STACK
//
// Pushes 0 on success, 1 on an invalid operand (memory left unchanged).
// Valid operands are those of the precompile (contracts_vecop.go):
// N = inLen/8 a power of two <= 2^16, inBit <= log2 N, op <= 8,
// mod < 2^32 (WHERE: the 256-bit mod word is the 32-byte mask),
// PERMUTE with mod = 0.
//
// The 2N big-endian lanes are processed in place in EVM memory by
// vecOpExecBE, shared with the precompile (pure Go, or C/AVX2 with
// -tags vecop_avx2): no copy of the input, and the N output lanes are
// written straight into memory unless the output range overlaps the input,
// in which case they go through a temporary buffer. No cgo in this file.
//
// Gas = memory expansion + VecopLookupGas(op, N), the precompile table.
// geth >= v1.17 returns GasCosts from gas functions: wrap the result as
// GasCosts{ExecutionGas: gas} when rebasing.

package vm

import (
	"math/bits"

	"github.com/holiman/uint256"
)

// vecOpOpcodeShape returns N and log2 N for a valid inLen.
func vecOpOpcodeShape(inLen uint64) (int, uint32, bool) {
	if inLen == 0 || inLen%8 != 0 {
		return 0, 0, false
	}
	n := inLen / 8
	if n > vecOpMaxN || n&(n-1) != 0 {
		return 0, 0, false
	}
	return int(n), uint32(bits.TrailingZeros64(n)), true
}

// gasVecop: memory expansion + table cost; an invalid operand costs
// vecOpInvalidGas (the handler then pushes 1).
func gasVecop(evm *EVM, contract *Contract, stack *Stack, mem *Memory, memorySize uint64) (uint64, error) {
	gas, err := memoryGasCost(mem, memorySize)
	if err != nil {
		return 0, err
	}
	g := uint64(vecOpInvalidGas)
	if inLen, op := stack.Back(1), stack.Back(4); inLen.IsUint64() && op.LtUint64(9) {
		if N, _, ok := vecOpOpcodeShape(inLen.Uint64()); ok {
			g = VecopLookupGas(int(op.Uint64()), N)
		}
	}
	if gas+g < gas {
		return 0, ErrGasUintOverflow
	}
	return gas + g, nil
}

// memoryVecop: max(inOffset + inLen, outOffset + inLen/2); zero-length
// ranges do not expand memory, offsets beyond 2^64 overflow.
func memoryVecop(stack *Stack) (uint64, bool) {
	inEnd, overflow := calcMemSize64(stack.Back(0), stack.Back(1))
	if overflow {
		return 0, true
	}
	outEnd, overflow := calcMemSize64WithUint(stack.Back(2), stack.Back(1).Uint64()/2)
	if overflow {
		return 0, true
	}
	return max(inEnd, outEnd), false
}

// opVecop is the EVM instruction handler for VECOP (0x4c).
func opVecop(pc *uint64, evm *EVM, scope *ScopeContext) ([]byte, error) {
	inOffsetU := scope.Stack.pop()
	inLenU := scope.Stack.pop()
	outOffsetU := scope.Stack.pop()
	inBitU := scope.Stack.pop()
	opU := scope.Stack.pop()
	modU := scope.Stack.pop()

	fail := func() ([]byte, error) {
		scope.Stack.push(uint256.NewInt(1))
		return nil, nil
	}

	// memoryVecop bounded both ranges: inLen and, for a valid inLen, the
	// offsets fit in uint64.
	inLen := inLenU.Uint64()
	N, logN, ok := vecOpOpcodeShape(inLen)
	if !ok || !opU.LtUint64(9) || !inBitU.LtUint64(uint64(logN)+1) {
		return fail()
	}
	op := int(opU.Uint64())
	inBit := uint32(inBitU.Uint64())
	var (
		mod  uint32
		mask []byte
	)
	if op == vecOpWhere {
		m := modU.Bytes32()
		mask = m[:]
	} else {
		if !modU.LtUint64(1 << 32) {
			return fail()
		}
		if mod = uint32(modU.Uint64()); op == vecOpPermute && mod != 0 {
			return fail()
		}
	}

	inOffset, outOffset := inOffsetU.Uint64(), outOffsetU.Uint64()
	outLen := inLen / 2
	lanes := scope.Memory.GetPtr(inOffset, inLen)
	if outOffset < inOffset+inLen && inOffset < outOffset+outLen {
		tmp := make([]byte, outLen)
		if vecOpExecBE(lanes, tmp, N, logN, inBit, op, mod, mask) != nil {
			return fail()
		}
		scope.Memory.Set(outOffset, outLen, tmp)
	} else if vecOpExecBE(lanes, scope.Memory.GetPtr(outOffset, outLen), N, logN, inBit, op, mod, mask) != nil {
		return fail()
	}
	scope.Stack.push(uint256.NewInt(0))
	return nil, nil
}
