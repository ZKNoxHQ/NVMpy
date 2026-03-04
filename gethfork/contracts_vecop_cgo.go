//go:build vecop_avx2

package vm

/*
#cgo CFLAGS: -mavx2 -O3 -std=c11
#include "precompile_vecop.c.inc"
*/
import "C"

import "unsafe"

// Run executes the VECOP precompile using the AVX2 C kernel.
func (v *vecOpPrecompile) Run(input []byte) ([]byte, error) {
	op, mod, inBit, outBit, outSide, in, N, err := vecOpParseInput(input)
	if err != nil {
		return nil, err
	}
	out := make([]uint32, 2*N)
	vecOpKernelAVX2(in, out, N, inBit, outBit, outSide, op, mod)
	return vecOpEncodeBE(out), nil
}

// vecOpKernelAVX2 calls the real C/AVX2 compute kernel.
func vecOpKernelAVX2(in, out []uint32, N int, inBit, outBit, outSide uint32, op int, mod uint32) {
	C.vecop_precompile_avx2(
		(*C.uint32_t)(unsafe.Pointer(&in[0])),
		(*C.uint32_t)(unsafe.Pointer(&out[0])),
		C.size_t(N),
		C.uint32_t(inBit),
		C.uint32_t(outBit),
		C.uint32_t(outSide),
		C.vecop_t(op),
		C.uint32_t(mod),
	)
}
