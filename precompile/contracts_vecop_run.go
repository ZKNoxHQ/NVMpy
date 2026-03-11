//go:build !vecop_avx2

package vm

// Run executes the VECOP precompile using the pure-Go kernel.
func (v *vecOpPrecompile) Run(input []byte) ([]byte, error) {
	op, mod, inBit, outBit, outSide, in, N, maskBytes, err := vecOpParseInput(input)
	if err != nil {
		return nil, err
	}
	out := make([]uint32, 2*N)

	if op == vecOpWhere {
		vecOpKernelWhere(in, out, N, inBit, outBit, outSide, maskBytes)
	} else {
		vecOpKernelGo(in, out, N, inBit, outBit, outSide, op, mod)
	}

	return vecOpEncodeBE(out), nil
}

// vecOpKernelAVX2 fallback: no CGO available, use Go kernel.
func vecOpKernelAVX2(in, out []uint32, N int, inBit, outBit, outSide uint32, op int, mod uint32) {
	vecOpKernelGo(in, out, N, inBit, outBit, outSide, op, mod)
}
