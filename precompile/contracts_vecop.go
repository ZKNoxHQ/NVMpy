package vm

import (
	"errors"
	"math/big"
)

// vecOpPrecompile implements the VECOP vector-arithmetic precompile.
//
// Address: 0x20
//
// ABI (staticcall, raw bytes, no Solidity ABI encoding):
//
//	Offset   Size   Field
//	  0       32    opFlag      bytes32  "+" / "-" / "*" / "dot-product" / "P"
//	 32       32    modulus     uint256  (must fit uint32, 0 = no mod)
//	 64       32    inIndexBit  uint256
//	 96       32    outIndexBit uint256
//	128       32    outSide     uint256  (0 or 1)
//	160       4*2N  lanes       uint32[] big-endian
//
type vecOpPrecompile struct{}

func (v *vecOpPrecompile) Name() string { return "vecop" }

// RequiredGas returns gas cost for VECOP.
func (v *vecOpPrecompile) RequiredGas(input []byte) uint64 {
	const (
		headerLen  = 160
		baseGas    = 50
		perElemGas = 1
	)
	if len(input) <= headerLen {
		return baseGas
	}
	totalLanes := uint64(len(input)-headerLen) / 4
	N := totalLanes / 2
	return baseGas + N*perElemGas
}

// --- Op constants ---

const (
	vecOpAdd     = 0
	vecOpSub     = 1
	vecOpMul     = 2
	vecOpDot     = 3
	vecOpPermute = 4
)

// --- Shared helpers ---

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

func vecOpParseInput(input []byte) (op int, modulus, inBit, outBit, outSide uint32, in []uint32, N int, err error) {
	if len(input) < 160 {
		return 0, 0, 0, 0, 0, nil, 0, errors.New("vecop: input too short")
	}

	opFlag := input[0:32]
	op, err = vecOpDecodeOp(opFlag)
	if err != nil {
		return
	}

	modBig := new(big.Int).SetBytes(input[32:64])
	inBitBig := new(big.Int).SetBytes(input[64:96])
	outBitBig := new(big.Int).SetBytes(input[96:128])
	outSideBig := new(big.Int).SetBytes(input[128:160])

	if !modBig.IsUint64() || !inBitBig.IsUint64() || !outBitBig.IsUint64() || !outSideBig.IsUint64() {
		return 0, 0, 0, 0, 0, nil, 0, errors.New("vecop: parameter overflow")
	}
	if modBig.Uint64() > 0xFFFFFFFF {
		return 0, 0, 0, 0, 0, nil, 0, errors.New("vecop: modulus exceeds uint32")
	}
	modulus = uint32(modBig.Uint64())
	inBit = uint32(inBitBig.Uint64())
	outBit = uint32(outBitBig.Uint64())
	outSide = uint32(outSideBig.Uint64())
	if outSide > 1 {
		return 0, 0, 0, 0, 0, nil, 0, errors.New("vecop: outSide must be 0 or 1")
	}

	// PERMUTE requires modulus == 0
	if op == vecOpPermute && modulus != 0 {
		return 0, 0, 0, 0, 0, nil, 0, errors.New("vecop: PERMUTE requires modulus=0")
	}

	laneData := input[160:]
	if len(laneData)%4 != 0 {
		return 0, 0, 0, 0, 0, nil, 0, errors.New("vecop: lane data not 4-byte aligned")
	}
	total := len(laneData) / 4
	if total < 2 || total%2 != 0 {
		return 0, 0, 0, 0, 0, nil, 0, errors.New("vecop: need even lanes >= 2")
	}
	N = total / 2
	in = vecOpDecodeBE(laneData, total)
	return
}

// --- Pure Go kernel (always available, no build tag) ---

func vecOpKernelGo(in, out []uint32, N int, inBit, outBit, outSide uint32, op int, mod uint32) {
	total := 2 * N
	copy(out[:total], in[:total])
	hasMod := mod != 0

	// Gather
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

	// Compute
	C := make([]uint32, N)
	switch op {
	case vecOpPermute:
		for j := 0; j < N; j++ {
			idx := A[j]
			if int(idx) < N {
				C[j] = B[idx]
			} else {
				C[j] = 0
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

	// Scatter
	ci := 0
	for i := 0; i < total && ci < N; i++ {
		if uint32((i>>outBit)&1) == outSide {
			out[i] = C[ci]
			ci++
		}
	}
}
