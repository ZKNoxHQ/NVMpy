package vm

// No build tag: installed only when the C kernel (vecop_avx2.c) is, so that a
// build without -tags vecop_avx2 (`make geth`) still compiles the C file.
// Run uses the C kernel only with -tags vecop_avx2 (contracts_vecop_run_avx2.go).

/*
#cgo CFLAGS: -mavx2 -O3
#include "vecop_avx2.h"
*/
import "C"

import (
	"fmt"
	"unsafe"
)

// vecOpCKernelSimple calls vecop_simple on native lanes (input 2N, output N);
// used by the differential tests, Run goes through vecOpCExecBE.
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

// vecOpCExecBE runs the single-pass C kernel on big-endian buffers:
// lanes (8N bytes, read in place), out (4N bytes, all written). out may be
// EVM memory (opcode) but must not overlap lanes.
func vecOpCExecBE(lanes, out []byte, N int, inBit uint32, op int, mod uint32, mask []byte) error {
	if N == 0 || len(lanes) < 8*N || len(out) < 4*N {
		return errVecOpShape
	}
	var m *C.uint8_t
	if op == vecOpWhere {
		if len(mask) < 32 {
			return errVecOpOp
		}
		m = (*C.uint8_t)(unsafe.Pointer(&mask[0]))
	}
	rc := C.vecop_run_be(
		(*C.uint8_t)(unsafe.Pointer(&lanes[0])),
		(*C.uint8_t)(unsafe.Pointer(&out[0])),
		C.size_t(N), C.uint32_t(inBit), C.vecop_t(op), C.uint32_t(mod), m,
	)
	if rc != 0 {
		return fmt.Errorf("vecop: C kernel returned %d", int(rc))
	}
	return nil
}
