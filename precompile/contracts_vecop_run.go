//go:build !vecop_avx2

package vm

// Run executes the VECOP precompile using the pure-Go kernel.
func (v *vecOpPrecompile) Run(input []byte) ([]byte, error) {
	op, mod, inBit, in, N, maskBytes, err := vecOpParseInput(input)
	if err != nil {
		return nil, err
	}

	var C []uint32
	if op == vecOpWhere {
		C = vecOpKernelWhere(in, N, inBit, maskBytes)
	} else {
		C = vecOpKernelGo(in, N, inBit, op, mod)
	}

	return vecOpEncodeBE(C), nil
}
