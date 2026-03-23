package vm

import (
	"errors"
	"math/big"
)

type vecOpPrecompile struct{}

func (v *vecOpPrecompile) Name() string { return "vecop" }

func (v *vecOpPrecompile) RequiredGas(input []byte) uint64 {
	const headerLen = 128
	if len(input) <= headerLen {
		return 50
	}
	totalLanes := uint64(len(input)-headerLen) / 4
	N := int(totalLanes / 2)
	if N < 4 {
		return 50
	}

	// Decode op from header byte [31] (last byte of first 32-byte word)
	op := -1
	if len(input) >= 32 {
		flag := input[31]
		switch flag {
		case 0x2B: // '+'
			op = 0
		case 0x2D: // '-'
			op = 1
		case 0x2A: // '*'
			op = 2
		case 0x50: // 'P'
			op = 4
		case 0x57: // 'W'
			op = 5
		case 0x52: // 'R'
			op = 6
		case 0x48: // 'H' (RESHAPE)
			op = 7
		case 0x54: // 'T' (STACK))
			op = 8
			op = 8
		default:
			// Check for "dot-product"
			if len(input) >= 32 && input[20] == 'd' {
				op = 3
			}
		}
	}

	return VecopLookupGas(op, N)
}

const (
	vecOpAdd       = 0
	vecOpSub       = 1
	vecOpMul       = 2
	vecOpDot       = 3
	vecOpPermute   = 4
	vecOpWhere     = 5
	vecOpRepeat    = 6
	vecOpReshape   = 7
	vecOpStack = 8
)

func vecOpDecodeOp(flag []byte) (int, error) {
	switch {
	case flag[31] == '+':
		return vecOpAdd, nil
	case flag[31] == '-':
		return vecOpSub, nil
	case flag[31] == '*':
		return vecOpMul, nil
	case flag[31] == 'P':
		return vecOpPermute, nil
	case flag[31] == 'W':
		return vecOpWhere, nil
	case flag[31] == 'R':
		return vecOpRepeat, nil
	case flag[31] == 'H':
		return vecOpReshape, nil
	case flag[31] == 'T':
		return vecOpStack, nil
	case vecOpIsDotProduct(flag):
		return vecOpDot, nil
	}
	return 0, errors.New("vecop: unknown op")
}

func vecOpIsDotProduct(flag []byte) bool {
	dp := []byte("dot-product")
	for i := 0; i+len(dp) <= len(flag); i++ {
		if string(flag[i:i+len(dp)]) == "dot-product" {
			return true
		}
	}
	return false
}

func vecOpDecodeBE(data []byte, n int) []uint32 {
	out := make([]uint32, n)
	for i := 0; i < n; i++ {
		off := i * 4
		out[i] = uint32(data[off])<<24 |
			uint32(data[off+1])<<16 |
			uint32(data[off+2])<<8 |
			uint32(data[off+3])
	}
	return out
}

func vecOpEncodeBE(lanes []uint32) []byte {
	out := make([]byte, len(lanes)*4)
	for i, v := range lanes {
		off := i * 4
		out[off] = byte(v >> 24)
		out[off+1] = byte(v >> 16)
		out[off+2] = byte(v >> 8)
		out[off+3] = byte(v)
	}
	return out
}

// vecOpParseInput parses the precompile input.
//
// Header: 128 bytes = [opFlag(32) | modulus/parameter(32) | inBit(32) | outBit(32)]
// Data: 8*N bytes = 2*N big-endian uint32
// Output: N uint32 (not 2N)
//
// For WHERE (op='W'): bytes 32..63 are the raw mask (32 bytes),
//   returned in maskBytes. modulus is 0.
// For all other ops: bytes 32..63 are modulus (uint256).
func vecOpParseInput(input []byte) (op int, modulus, inBit, outBit uint32, in []uint32, N int, maskBytes []byte, err error) {
	if len(input) < 128 {
		return 0, 0, 0, 0, nil, 0, nil, errors.New("vecop: input too short")
	}

	opFlag := input[0:32]
	op, err = vecOpDecodeOp(opFlag)
	if err != nil {
		return
	}

	inBitBig := new(big.Int).SetBytes(input[64:96])
	outBitBig := new(big.Int).SetBytes(input[96:128])

	if !inBitBig.IsUint64() || !outBitBig.IsUint64() {
		return 0, 0, 0, 0, nil, 0, nil, errors.New("vecop: parameter overflow")
	}
	inBit = uint32(inBitBig.Uint64())
	outBit = uint32(outBitBig.Uint64())

	if op == vecOpWhere {
		// Slot 1 is the raw 32-byte mask
		maskBytes = make([]byte, 32)
		copy(maskBytes, input[32:64])
		modulus = 0
	} else {
		modBig := new(big.Int).SetBytes(input[32:64])
		if !modBig.IsUint64() || modBig.Uint64() > 0xFFFFFFFF {
			return 0, 0, 0, 0, nil, 0, nil, errors.New("vecop: modulus exceeds uint32")
		}
		modulus = uint32(modBig.Uint64())
		if op == vecOpPermute && modulus != 0 {
			return 0, 0, 0, 0, nil, 0, nil, errors.New("vecop: PERMUTE requires modulus=0")
		}
	}

	laneData := input[128:]
	if len(laneData)%4 != 0 {
		return 0, 0, 0, 0, nil, 0, nil, errors.New("vecop: lane data not 4-byte aligned")
	}
	total := len(laneData) / 4
	if total < 2 || total%2 != 0 {
		return 0, 0, 0, 0, nil, 0, nil, errors.New("vecop: need even lanes >= 2")
	}
	N = total / 2
	in = vecOpDecodeBE(laneData, total)
	return
}

// --- Pure Go kernel: arithmetic + permute ---
// Input: in[2N], output: C[N] permuted by outBit.

// expand inserts a 0 bit at position b: j → (hi << (b+1)) | lo
func vecOpExpand(j, b uint32) uint32 {
	lo := j & ((1 << b) - 1)
	hi := j >> b
	return lo | (hi << (b + 1))
}

// contract removes bit b (must be 0): i → (hi << b) | lo
func vecOpContract(i, b uint32) uint32 {
	lo := i & ((1 << b) - 1)
	hi := i >> (b + 1)
	return lo | (hi << b)
}

func vecOpKernelGo(in []uint32, N int, inBit, outBit uint32, op int, mod uint32) []uint32 {
	total := 2 * N
	hasMod := mod != 0

	A := make([]uint32, N)
	B := make([]uint32, N)
	ai, bi := 0, 0
	for i := 0; i < total; i++ {
		if (i>>inBit)&1 == 0 {
			if ai < N {
				A[ai] = in[i]
				ai++
			}
		} else {
			if bi < N {
				B[bi] = in[i]
				bi++
			}
		}
	}

	C := make([]uint32, N)
	switch op {
	case vecOpRepeat:
		K := int(mod)
		if K < 1 || K > N {
			K = N
		}
		for j := 0; j < N; j++ {
			C[j] = A[(j*K)/N]
		}
	case vecOpReshape:
		K := int(mod)
		if K < 2 || K > N || N%K != 0 {
			K = N // identity
		}
		cols := N / K
		for j := 0; j < N; j++ {
			C[j] = A[(j%K)*cols+(j/K)]
		}
	case vecOpStack:
		// STACK(K, block): interpret A[N] as (K, N/(K*block), block),
		// transpose axes 0 and 1 → (N/(K*block), K, block), flatten.
		// C[j] = A[(j/block%K)*(N/K) + (j/(K*block))*block + j%block]
		// mod/parameter encodes: K in lower 16 bits, block in upper 16 bits
		K := int(mod & 0xFFFF)
		block := int(mod >> 16)
		if K < 2 || block < 1 || N%(K*block) != 0 {
			K = 2; block = 1
		}
		partSz := N / K
		for j := 0; j < N; j++ {
			b := j % block
			kIdx := (j / block) % K
			gIdx := j / (K * block)
			C[j] = A[kIdx*partSz+gIdx*block+b]
		}
	case vecOpPermute:
		for j := 0; j < N; j++ {
			idx := A[j]
			if int(idx) < N {
				C[j] = B[idx]
			}
		}
	case vecOpDot:
		var acc uint64
		for j := 0; j < N; j++ {
			acc += uint64(A[j]) * uint64(B[j])
			if hasMod {
				acc %= uint64(mod)
			}
		}
		if hasMod {
			C[0] = uint32(acc % uint64(mod))
		} else {
			C[0] = uint32(acc)
		}
	default:
		for j := 0; j < N; j++ {
			var r uint64
			switch op {
			case vecOpAdd:
				r = uint64(A[j]) + uint64(B[j])
				if hasMod {
					r %= uint64(mod)
				}
			case vecOpSub:
				if hasMod {
					r = uint64(A[j]) + uint64(mod) - uint64(B[j])
					r %= uint64(mod)
				} else {
					r = uint64(A[j] - B[j])
				}
			case vecOpMul:
				r = uint64(A[j]) * uint64(B[j])
				if hasMod {
					r %= uint64(mod)
				}
			}
			C[j] = uint32(r)
		}
	}

	// Output permutation by outBit
	if inBit == outBit {
		return C // identity
	}
	out := make([]uint32, N)
	for k := 0; k < N; k++ {
		pos2N := vecOpExpand(uint32(k), outBit)
		j := vecOpContract(pos2N, inBit)
		out[k] = C[j]
	}
	return out
}

// --- Pure Go kernel: WHERE ---

func vecOpKernelWhere(in []uint32, N int, inBit, outBit uint32, mask []byte) []uint32 {
	total := 2 * N

	A := make([]uint32, N)
	B := make([]uint32, N)
	ai, bi := 0, 0
	for i := 0; i < total; i++ {
		if (i>>inBit)&1 == 0 {
			if ai < N {
				A[ai] = in[i]
				ai++
			}
		} else {
			if bi < N {
				B[bi] = in[i]
				bi++
			}
		}
	}

	C := make([]uint32, N)
	for j := 0; j < N; j++ {
		byteIdx := (j % 256) / 8
		bitIdx := uint(7 - (j % 8))
		if (mask[byteIdx]>>bitIdx)&1 == 1 {
			C[j] = B[j]
		} else {
			C[j] = A[j]
		}
	}

	// Output permutation by outBit
	if inBit == outBit {
		return C
	}
	out := make([]uint32, N)
	for k := 0; k < N; k++ {
		pos2N := vecOpExpand(uint32(k), outBit)
		j := vecOpContract(pos2N, inBit)
		out[k] = C[j]
	}
	return out
}
