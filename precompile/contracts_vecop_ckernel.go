//go:build vecop_avx2

package vm

/*
#cgo CFLAGS: -mavx2 -O3
#include "vecop_avx2.h"
*/
import "C"

import (
	"fmt"
	"unsafe"
)

// vecOpCKernelSimple calls the C/AVX2 kernel (input 2N, output N).
// The shape is validated by vecOpParseInput; the C side re-checks it and
// returns a negative code instead of touching memory out of bounds.
func vecOpCKernelSimple(in []uint32, N int, inBit uint32, op int, mod uint32) ([]uint32, error) {
	if len(in) != 2*N || N == 0 {
		return nil, errVecOpShape
	}
	out := make([]uint32, N)
	rc := C.vecop_simple(
		(*C.uint32_t)(unsafe.Pointer(&in[0])),
		(*C.uint32_t)(unsafe.Pointer(&out[0])),
		C.size_t(N),
		C.uint32_t(inBit),
		C.vecop_t(op), C.uint32_t(mod),
	)
	if rc != 0 {
		return nil, fmt.Errorf("vecop: C kernel returned %d", int(rc))
	}
	return out, nil
}
