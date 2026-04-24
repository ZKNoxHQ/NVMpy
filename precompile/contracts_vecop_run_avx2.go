//go:build vecop_avx2

package vm

// Run executes the VECOP precompile using the C/AVX2 kernel.
func (v *vecOpPrecompile) Run(input []byte) ([]byte, error) {
	op, mod, inBit, in, N, maskBytes, err := vecOpParseInput(input)
	if err != nil {
		return nil, err
	}

	var C []uint32
	if op == vecOpWhere {
		// vecop_simple doesn't handle WHERE; use Go kernel
		C = vecOpKernelWhere(in, N, inBit, maskBytes)
	} else {
		C = vecOpCKernelSimple(in, N, inBit, op, mod)
	}

	return vecOpEncodeBE(C), nil
}
