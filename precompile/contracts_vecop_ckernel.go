package vm

/*
#cgo CFLAGS: -mavx2 -O3
#include "precompile_fast.h"
*/
import "C"
import "unsafe"

// vecOpCKernel calls the C/AVX2 kernel directly (for benchmarking).
func vecOpCKernel(in, out []uint32, N int, inBit, outBit, outSide uint32, op int, mod uint32) {
	C.vecop_precompile_avx2(
		(*C.uint32_t)(unsafe.Pointer(&in[0])),
		(*C.uint32_t)(unsafe.Pointer(&out[0])),
		C.size_t(N),
		C.uint32_t(inBit), C.uint32_t(outBit), C.uint32_t(outSide),
		C.vecop_t(op), C.uint32_t(mod),
	)
}

// vecOpCWhere calls the C WHERE kernel directly (for benchmarking).
func vecOpCWhere(in, out []uint32, N int, inBit, outBit, outSide uint32, mask []byte) {
	C.vecop_where(
		(*C.uint32_t)(unsafe.Pointer(&in[0])),
		(*C.uint32_t)(unsafe.Pointer(&out[0])),
		C.size_t(N),
		C.uint32_t(inBit), C.uint32_t(outBit), C.uint32_t(outSide),
		(*C.uint8_t)(unsafe.Pointer(&mask[0])),
	)
}
