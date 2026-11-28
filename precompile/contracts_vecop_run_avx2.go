//go:build vecop_avx2

package vm

// vecOpExecBE: C/AVX2 build, single pass on the big-endian lanes in C
// (vecop_run_be in precompile_fast.c), every op including WHERE.
func vecOpExecBE(lanes, out []byte, N int, logN, inBit uint32, op int, mod uint32, mask []byte) error {
	return vecOpCExecBE(lanes, out, N, inBit, op, mod, mask)
}
