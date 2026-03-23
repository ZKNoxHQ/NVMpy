//go:build !vecop_avx2

package vm

// Run executes the VECOP precompile using the pure-Go kernel.
func (v *vecOpPrecompile) Run(input []byte) ([]byte, error) {
	op, mod, inBit, outBit, in, N, maskBytes, err := vecOpParseInput(input)
	if err != nil {
		return nil, err
	}

	var C []uint32
	if op == vecOpWhere {
		C = vecOpKernelWhere(in, N, inBit, outBit, maskBytes)
	} else {
		C = vecOpKernelGo(in, N, inBit, outBit, op, mod)
	}

	return vecOpEncodeBE(C), nil
}

// vecOpKernelAVX2 fallback: no CGO available, use Go kernel.
func vecOpKernelAVX2(in []uint32, N int, inBit, outBit uint32, op int, mod uint32) []uint32 {
	return vecOpKernelGo(in, N, inBit, outBit, op, mod)
}
