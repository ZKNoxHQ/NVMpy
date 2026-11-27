package vm

import (
	"fmt"
	"testing"
)

var sizes = []int{4, 8, 16, 32, 64, 128, 256, 512, 1024}

func benchGoKernel(b *testing.B, op int, N int) {
	in := make([]uint32, 2*N)
	for i := range in {
		in[i] = uint32(i*37+5) % 12289
	}
	mod := uint32(12289)
	if op == vecOpRepeat {
		mod = 2
	}
	if op == vecOpReshape {
		mod = 4
	}
	if op == vecOpPermute {
		mod = 0
	}
	if op == vecOpStack {
		mod = 2 | (2 << 16)
	}
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		_ = vecOpKernelGo(in, N, benchInBit(N), op, mod)
	}
}

func BenchmarkGoKernelAdd(b *testing.B) {
	for _, n := range sizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { benchGoKernel(b, vecOpAdd, n) })
	}
}
func BenchmarkGoKernelSub(b *testing.B) {
	for _, n := range sizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { benchGoKernel(b, vecOpSub, n) })
	}
}
func BenchmarkGoKernelMul(b *testing.B) {
	for _, n := range sizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { benchGoKernel(b, vecOpMul, n) })
	}
}
func BenchmarkGoKernelDot(b *testing.B) {
	for _, n := range sizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { benchGoKernel(b, vecOpDot, n) })
	}
}
func BenchmarkGoKernelPermute(b *testing.B) {
	for _, n := range sizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { benchGoKernel(b, vecOpPermute, n) })
	}
}
func BenchmarkGoKernelWhere(b *testing.B) {
	for _, n := range sizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) {
			in := make([]uint32, 2*n)
			for i := range in {
				in[i] = uint32(i)
			}
			mask := make([]byte, 32)
			mask[31] = 0x55
			b.ResetTimer()
			for i := 0; i < b.N; i++ {
				_ = vecOpKernelWhere(in, n, benchInBit(n), mask)
			}
		})
	}
}
func BenchmarkGoKernelRep(b *testing.B) {
	for _, n := range sizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { benchGoKernel(b, vecOpRepeat, n) })
	}
}
func BenchmarkGoKernelReshape(b *testing.B) {
	for _, n := range sizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { benchGoKernel(b, vecOpReshape, n) })
	}
}
func BenchmarkGoKernelStack(b *testing.B) {
	for _, n := range sizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { benchGoKernel(b, vecOpStack, n) })
	}
}

// benchInBit is the largest valid inBit for N (identity split, as in the NTT
// MUL calls); the lower values exercise the gather and cost more, see
// BenchmarkVecopRun.
func benchInBit(N int) uint32 {
	b := uint32(0)
	for 1<<(b+1) <= N {
		b++
	}
	return b
}
