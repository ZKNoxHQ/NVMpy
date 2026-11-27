//go:build vecop_avx2

package vm

// Run executes the VECOP precompile with the C/AVX2 kernel (WHERE in Go).
func (v *vecOpPrecompile) Run(input []byte) ([]byte, error) {
	op, mod, inBit, in, N, maskBytes, err := vecOpParseInput(input)
	if err != nil {
		return nil, err
	}

	var C []uint32
	if op == vecOpWhere {
		C = vecOpKernelWhere(in, N, inBit, maskBytes)
	} else if C, err = vecOpCKernelSimple(in, N, inBit, op, mod); err != nil {
		return nil, err
	}

	return vecOpEncodeBE(C), nil
}
