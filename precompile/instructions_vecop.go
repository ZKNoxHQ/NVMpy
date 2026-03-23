// instructions_vecop.go -- VECOP opcode (0x4c) EVM handler
// New spec: 7 stack items, output N (not 2N), uses vecop_simple().
//
// Stack (7 pops, 1 push):
//   inOffset | inLen | outOffset | inBit | outBit | op | mod
//
// ops: 0=ADD 1=SUB 2=MUL 3=DOT 4=PERMUTE 5=WHERE 6=REPEAT 7=RESHAPE 8=STACK

package vm

// #cgo CFLAGS: -mavx2 -O3 -march=native
// #include "vecop_avx2.h"
// #include <stdlib.h>
import "C"
import (
	"encoding/binary"
	"math/bits"
	"unsafe"

	"github.com/holiman/uint256"
)

// gasVecop: gas from lookup table, indexed by op and N
func gasVecop(evm *EVM, contract *Contract, stack *Stack, mem *Memory, memExpansion uint64) (uint64, error) {
	inLen := stack.Back(1).Uint64()
	N := int(inLen / 8)
	op := int(stack.Back(5).Uint64())
	return VecopLookupGas(op, N), nil
}

// memoryVecop: upper bound = max(inOffset+inLen, outOffset+inLen/2)
func memoryVecop(stack *Stack) (uint64, bool) {
	inOffset := stack.Back(0).Uint64()
	inLen := stack.Back(1).Uint64()
	outOffset := stack.Back(2).Uint64()
	outLen := inLen / 2 // N output

	inEnd := inOffset + inLen
	outEnd := outOffset + outLen
	if inEnd < inOffset || outEnd < outOffset {
		return 0, true // overflow
	}
	end := inEnd
	if outEnd > end {
		end = outEnd
	}
	return end, false
}

// opVecop is the EVM instruction handler for VECOP (0x4c).
//
// Pops 7, pushes 1 (0=ok, 1=error):
//   inOffset, inLen, outOffset, inBit, outBit, op, mod
func opVecop(pc *uint64, evm *EVM, scope *ScopeContext) ([]byte, error) {
	inOffsetU := scope.Stack.pop()
	inLenU := scope.Stack.pop()
	outOffsetU := scope.Stack.pop()
	inBitU := scope.Stack.pop()
	_ = scope.Stack.pop() // outBit (unused by vecop_simple, kept for ABI compat)
	opU := scope.Stack.pop()
	modulusU := scope.Stack.pop()

	inOffset := inOffsetU.Uint64()
	inLen := inLenU.Uint64()
	outOffset := outOffsetU.Uint64()
	inBit := uint32(inBitU.Uint64())
	opInt := opU.Uint64()

	// Validate
	if inLen == 0 || inLen%8 != 0 || bits.OnesCount64(inLen/8) != 1 {
		scope.Stack.push(uint256.NewInt(1))
		return nil, nil
	}
	N := inLen / 8
	outLen := inLen / 2 // N uint32 = 4*N bytes

	// Read input from EVM memory (big-endian)
	inData := scope.Memory.GetCopy(inOffset, inLen)
	outData := make([]byte, outLen)

	// ── Byte-swap: EVM big-endian → native little-endian (x86) ──
	for i := uint64(0); i < inLen; i += 4 {
		inData[i], inData[i+3] = inData[i+3], inData[i]
		inData[i+1], inData[i+2] = inData[i+2], inData[i+1]
	}

	// ── Dispatch to C kernel ──
	modulus := uint32(modulusU.Uint64())
	C.vecop_simple(
		(*C.uint32_t)(unsafe.Pointer(&inData[0])),
		(*C.uint32_t)(unsafe.Pointer(&outData[0])),
		C.size_t(N),
		C.uint32_t(inBit),
		C.vecop_t(opInt),
		C.uint32_t(modulus),
	)

	// ── Byte-swap: native little-endian → EVM big-endian ──
	for i := uint64(0); i < outLen; i += 4 {
		outData[i], outData[i+3] = outData[i+3], outData[i]
		outData[i+1], outData[i+2] = outData[i+2], outData[i+1]
	}

	scope.Memory.Set(outOffset, outLen, outData)
	scope.Stack.push(uint256.NewInt(0))
	return nil, nil
}

var _ = binary.LittleEndian
