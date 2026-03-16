package vm

import (
	"encoding/binary"
	"fmt"
	"math/big"
	"testing"
)

// ═══════════════════════════════════════════════════════════════════════
//  Input builders for precompile Run() path
// ═══════════════════════════════════════════════════════════════════════

func benchBuildInput(op string, mod uint32, N int) []byte {
	bit := 0
	for tmp := N; tmp > 1; tmp >>= 1 {
		bit++
	}
	totalLanes := 2 * N
	buf := make([]byte, 160+totalLanes*4)
	copy(buf[32-len(op):32], []byte(op))
	new(big.Int).SetUint64(uint64(mod)).FillBytes(buf[32:64])
	new(big.Int).SetUint64(uint64(bit)).FillBytes(buf[64:96])
	new(big.Int).SetUint64(uint64(bit)).FillBytes(buf[96:128])
	// outSide = 0
	for i := 0; i < totalLanes; i++ {
		binary.BigEndian.PutUint32(buf[160+i*4:], uint32((i*37+5)%12289))
	}
	return buf
}

func benchBuildWhere(N int) []byte {
	bit := 0
	for tmp := N; tmp > 1; tmp >>= 1 {
		bit++
	}
	totalLanes := 2 * N
	buf := make([]byte, 160+totalLanes*4)
	buf[31] = 'W'
	for i := 32; i < 64; i++ {
		buf[i] = 0x55
	}
	new(big.Int).SetUint64(uint64(bit)).FillBytes(buf[64:96])
	new(big.Int).SetUint64(uint64(bit)).FillBytes(buf[96:128])
	for i := 0; i < totalLanes; i++ {
		binary.BigEndian.PutUint32(buf[160+i*4:], uint32((i*37+5)%12289))
	}
	return buf
}

func benchBuildRepeat(N, K int) []byte {
	bit := 0
	for tmp := N; tmp > 1; tmp >>= 1 {
		bit++
	}
	totalLanes := 2 * N
	buf := make([]byte, 160+totalLanes*4)
	buf[31] = 'R'
	new(big.Int).SetUint64(uint64(K)).FillBytes(buf[32:64])
	new(big.Int).SetUint64(uint64(bit)).FillBytes(buf[64:96])
	new(big.Int).SetUint64(uint64(bit)).FillBytes(buf[96:128])
	for i := 0; i < K; i++ {
		binary.BigEndian.PutUint32(buf[160+i*4:], uint32((i*37+5)%12289))
	}
	return buf
}

func benchBuildPermute(N int) []byte {
	bit := 0
	for tmp := N; tmp > 1; tmp >>= 1 {
		bit++
	}
	totalLanes := 2 * N
	buf := make([]byte, 160+totalLanes*4)
	buf[31] = 'P'
	new(big.Int).SetUint64(uint64(bit)).FillBytes(buf[64:96])
	new(big.Int).SetUint64(uint64(bit)).FillBytes(buf[96:128])
	for i := 0; i < N; i++ {
		binary.BigEndian.PutUint32(buf[160+i*4:], uint32(N-1-i))
	}
	for i := 0; i < N; i++ {
		binary.BigEndian.PutUint32(buf[160+(N+i)*4:], uint32(i*7+3))
	}
	return buf
}

// ═══════════════════════════════════════════════════════════════════════
//  Helper: prepare Go kernel args (no parsing overhead)
// ═══════════════════════════════════════════════════════════════════════

func benchPrepareKernel(N int) (in, out []uint32, bit uint32) {
	bit = 0
	for tmp := N; tmp > 1; tmp >>= 1 {
		bit++
	}
	in = make([]uint32, 2*N)
	for i := range in {
		in[i] = uint32((i*37 + 5) % 12289)
	}
	out = make([]uint32, 2*N)
	return
}

// ═══════════════════════════════════════════════════════════════════════
//  Sizes to test
// ═══════════════════════════════════════════════════════════════════════

var benchSizes = []int{4, 8, 16, 32, 64, 128, 256, 512, 1024}

// ═══════════════════════════════════════════════════════════════════════
//  Pure Go kernel benchmarks (no parsing, no BE encode/decode)
// ═══════════════════════════════════════════════════════════════════════

func BenchmarkGoKernelAdd(b *testing.B) {
	for _, n := range benchSizes {
		in, out, bit := benchPrepareKernel(n)
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) {
			for i := 0; i < b.N; i++ {
				vecOpKernelGo(in, out, n, bit, bit, 0, vecOpAdd, 12289)
			}
		})
	}
}

func BenchmarkGoKernelSub(b *testing.B) {
	for _, n := range benchSizes {
		in, out, bit := benchPrepareKernel(n)
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) {
			for i := 0; i < b.N; i++ {
				vecOpKernelGo(in, out, n, bit, bit, 0, vecOpSub, 12289)
			}
		})
	}
}

func BenchmarkGoKernelMul(b *testing.B) {
	for _, n := range benchSizes {
		in, out, bit := benchPrepareKernel(n)
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) {
			for i := 0; i < b.N; i++ {
				vecOpKernelGo(in, out, n, bit, bit, 0, vecOpMul, 12289)
			}
		})
	}
}

func BenchmarkGoKernelDot(b *testing.B) {
	for _, n := range benchSizes {
		in, out, bit := benchPrepareKernel(n)
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) {
			for i := 0; i < b.N; i++ {
				vecOpKernelGo(in, out, n, bit, bit, 0, vecOpDot, 12289)
			}
		})
	}
}

func BenchmarkGoKernelPermute(b *testing.B) {
	for _, n := range benchSizes {
		in, out, bit := benchPrepareKernel(n)
		// Set up reverse indices in A
		for i := 0; i < n; i++ {
			in[i] = uint32(n - 1 - i)
		}
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) {
			for i := 0; i < b.N; i++ {
				vecOpKernelGo(in, out, n, bit, bit, 0, vecOpPermute, 0)
			}
		})
	}
}

func BenchmarkGoKernelWhere(b *testing.B) {
	for _, n := range benchSizes {
		in, out, bit := benchPrepareKernel(n)
		mask := make([]byte, 32)
		for i := range mask {
			mask[i] = 0x55
		}
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) {
			for i := 0; i < b.N; i++ {
				vecOpKernelWhere(in, out, n, bit, bit, 0, mask)
			}
		})
	}
}

func BenchmarkGoKernelRepeat(b *testing.B) {
	for _, n := range benchSizes {
		for _, k := range []int{2, 8, 64} {
			if k > n {
				continue
			}
			in, out, bit := benchPrepareKernel(n)
			b.Run(fmt.Sprintf("N=%d/K=%d", n, k), func(b *testing.B) {
				for i := 0; i < b.N; i++ {
					vecOpKernelGo(in, out, n, bit, bit, 0, vecOpRepeat, uint32(k))
				}
			})
		}
	}
}

func BenchmarkGoKernelReshape(b *testing.B) {
	for _, n := range benchSizes {
		k := 4
		if k > n {
			k = 2
		}
		in, out, bit := benchPrepareKernel(n)
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) {
			for i := 0; i < b.N; i++ {
				vecOpKernelGo(in, out, n, bit, bit, 0, vecOpReshape, uint32(k))
			}
		})
	}
}

// ═══════════════════════════════════════════════════════════════════════
//  Full precompile Run() benchmarks (includes parsing + BE encode/decode)
// ═══════════════════════════════════════════════════════════════════════

func BenchmarkRunAdd(b *testing.B) {
	for _, n := range benchSizes {
		input := benchBuildInput("+", 12289, n)
		pc := &vecOpPrecompile{}
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) {
			for i := 0; i < b.N; i++ {
				pc.Run(input)
			}
		})
	}
}

func BenchmarkRunSub(b *testing.B) {
	for _, n := range benchSizes {
		input := benchBuildInput("-", 12289, n)
		pc := &vecOpPrecompile{}
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) {
			for i := 0; i < b.N; i++ {
				pc.Run(input)
			}
		})
	}
}

func BenchmarkRunMul(b *testing.B) {
	for _, n := range benchSizes {
		input := benchBuildInput("*", 12289, n)
		pc := &vecOpPrecompile{}
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) {
			for i := 0; i < b.N; i++ {
				pc.Run(input)
			}
		})
	}
}

func BenchmarkRunDot(b *testing.B) {
	for _, n := range benchSizes {
		input := benchBuildInput("dot-product", 12289, n)
		pc := &vecOpPrecompile{}
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) {
			for i := 0; i < b.N; i++ {
				pc.Run(input)
			}
		})
	}
}

func BenchmarkRunPermute(b *testing.B) {
	for _, n := range benchSizes {
		input := benchBuildPermute(n)
		pc := &vecOpPrecompile{}
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) {
			for i := 0; i < b.N; i++ {
				pc.Run(input)
			}
		})
	}
}

func BenchmarkRunWhere(b *testing.B) {
	for _, n := range benchSizes {
		input := benchBuildWhere(n)
		pc := &vecOpPrecompile{}
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) {
			for i := 0; i < b.N; i++ {
				pc.Run(input)
			}
		})
	}
}

func BenchmarkRunRepeat(b *testing.B) {
	for _, n := range benchSizes {
		for _, k := range []int{2, 8, 64} {
			if k > n {
				continue
			}
			input := benchBuildRepeat(n, k)
			pc := &vecOpPrecompile{}
			b.Run(fmt.Sprintf("N=%d/K=%d", n, k), func(b *testing.B) {
				for i := 0; i < b.N; i++ {
					pc.Run(input)
				}
			})
		}
	}
}

// ═══════════════════════════════════════════════════════════════════════
//  Reference: ecrecover (precompile 0x01, 3000 gas)
// ═══════════════════════════════════════════════════════════════════════

func BenchmarkRefEcrecover(b *testing.B) {
	// Valid ecrecover input: hash(32) + v(32) + r(32) + s(32) = 128 bytes
	// Using a known test vector
	input := make([]byte, 128)
	// hash = keccak256("test")
	hash := []byte{0x9c, 0x22, 0xff, 0x5f, 0x21, 0xf0, 0xb8, 0x1b,
		0x11, 0x3e, 0x63, 0xf7, 0xdb, 0x6d, 0xa9, 0x4f,
		0xed, 0xef, 0x11, 0xb2, 0x11, 0x9b, 0x40, 0x88,
		0xb8, 0x9f, 0xb5, 0x91, 0xda, 0x73, 0x49, 0x39}
	copy(input[0:32], hash)
	// v = 27
	input[63] = 27
	// r = some valid r
	input[64+31] = 1
	// s = some valid s
	input[96+31] = 2

	ec := &ecrecover{}
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		ec.Run(input)
	}
}
