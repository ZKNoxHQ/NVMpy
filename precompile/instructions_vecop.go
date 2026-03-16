// instructions_vecop.go -- VECOP opcode (0x4c) EVM handler
// CGo bridge to the AVX2 Barrett-reduction kernel in vecop_avx2.c
//
// Fixes vs original:
//   - Byte-swap BE↔LE: EVM memory is big-endian, C kernel expects native (LE on x86)
//   - WHERE (op=5): reads 32-byte mask from modulus field, calls vecop_where()
//   - REPEAT (op=6): already works (modulus=K as uint32)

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

// gasVecop: gas = VecopBaseGas + N*VecopPerElem
func gasVecop(evm *EVM, contract *Contract, stack *Stack, mem *Memory, memExpansion uint64) (uint64, error) {
	inLen := stack.Back(1).Uint64()
	N := int(inLen / 8)
	op := int(stack.Back(6).Uint64())
	return VecopLookupGas(op, N), nil
}

// memoryVecop: upper bound = max(inOffset+inLen, outOffset+inLen)
func memoryVecop(stack *Stack) (uint64, bool) {
	inOffset := stack.Back(0).Uint64()
	inLen := stack.Back(1).Uint64()
	outOffset := stack.Back(2).Uint64()

	inEnd := inOffset + inLen
	outEnd := outOffset + inLen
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
// Pops (8 items, top → bottom):
//   inOffset, inLen, outOffset, inIndexBit, outIndexBit, outSide, op, modulus
//
// op: 0=ADD 1=SUB 2=MUL 3=DOT 4=PERMUTE 5=WHERE 6=REPEAT 7=RESHAPE
// For WHERE: modulus is a 32-byte mask (full uint256).
// For REPEAT: modulus is K (repeat factor, uint32).
// For RESHAPE: modulus is K (rows), transpose reshape(K, N/K).
//
// Pushes: 0 on success, 1 on invalid input.
func opVecop(pc *uint64, evm *EVM, scope *ScopeContext) ([]byte, error) {
	inOffsetU := scope.Stack.pop()
	inLenU := scope.Stack.pop()
	outOffsetU := scope.Stack.pop()
	inBitU := scope.Stack.pop()
	outBitU := scope.Stack.pop()
	outSideU := scope.Stack.pop()
	opU := scope.Stack.pop()
	modulusU := scope.Stack.pop()

	inOffset := inOffsetU.Uint64()
	inLen := inLenU.Uint64()
	outOffset := outOffsetU.Uint64()
	inBit := uint32(inBitU.Uint64())
	outBit := uint32(outBitU.Uint64())
	outSide := uint32(outSideU.Uint64())
	opInt := opU.Uint64()

	// Validate
	if inLen == 0 || inLen%8 != 0 || bits.OnesCount64(inLen/8) != 1 {
		scope.Stack.push(uint256.NewInt(1))
		return nil, nil
	}
	N := inLen / 8

	inData := scope.Memory.GetCopy(inOffset, inLen)
	outData := make([]byte, inLen)

	// ── Byte-swap: EVM big-endian → native little-endian (x86) ──
	for i := uint64(0); i < inLen; i += 4 {
		inData[i], inData[i+3] = inData[i+3], inData[i]
		inData[i+1], inData[i+2] = inData[i+2], inData[i+1]
	}

	// ── Dispatch ────────────────────────────────────────────────
	if opInt == 5 {
		// WHERE: modulus field = 32-byte mask
		mask := modulusU.Bytes32()
		C.vecop_where(
			(*C.uint32_t)(unsafe.Pointer(&inData[0])),
			(*C.uint32_t)(unsafe.Pointer(&outData[0])),
			C.size_t(N),
			C.uint32_t(inBit), C.uint32_t(outBit), C.uint32_t(outSide),
			(*C.uint8_t)(unsafe.Pointer(&mask[0])),
		)
	} else {
		modulus := uint32(modulusU.Uint64())
		C.vecop_precompile_avx2(
			(*C.uint32_t)(unsafe.Pointer(&inData[0])),
			(*C.uint32_t)(unsafe.Pointer(&outData[0])),
			C.size_t(N),
			C.uint32_t(inBit), C.uint32_t(outBit), C.uint32_t(outSide),
			C.vecop_t(opInt), C.uint32_t(modulus),
		)
	}

	// ── Byte-swap: native little-endian → EVM big-endian ────────
	for i := uint64(0); i < inLen; i += 4 {
		outData[i], outData[i+3] = outData[i+3], outData[i]
		outData[i+1], outData[i+2] = outData[i+2], outData[i+1]
	}

	scope.Memory.Set(outOffset, inLen, outData)
	scope.Stack.push(uint256.NewInt(0))
	return nil, nil
}

var _ = binary.LittleEndian
