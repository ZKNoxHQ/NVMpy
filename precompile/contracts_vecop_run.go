//go:build !vecop_avx2

package vm

// vecOpExecBE: pure Go build, single pass on the big-endian lanes.
func vecOpExecBE(lanes, out []byte, N int, logN, inBit uint32, op int, mod uint32, mask []byte) error {
	vecOpExecBEGo(lanes, out, N, logN, inBit, op, mod, mask)
	return nil
}
