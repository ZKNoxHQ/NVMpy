package vm

/*
#cgo CFLAGS: -mavx2 -O3
#include "precompile_fast.h"
*/
import "C"
import "unsafe"

// vecOpCKernelSimple calls the C/AVX2 simplified kernel (input 2N, output N).
func vecOpCKernelSimple(in []uint32, N int, inBit uint32, op int, mod uint32) []uint32 {
	out := make([]uint32, N)
	C.vecop_simple(
		(*C.uint32_t)(unsafe.Pointer(&in[0])),
		(*C.uint32_t)(unsafe.Pointer(&out[0])),
		C.size_t(N),
		C.uint32_t(inBit),
		C.vecop_t(op), C.uint32_t(mod),
	)
	return out
}
