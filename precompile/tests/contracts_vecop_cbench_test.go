//go:build vecop_avx2

package vm

import (
	"fmt"
	"testing"
)

func benchCKernel(b *testing.B, op int, N int) {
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
		_, _ = vecOpCKernelSimple(in, N, benchInBit(N), op, mod)
	}
}

func BenchmarkCKernelAdd(b *testing.B) {
	for _, n := range sizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { benchCKernel(b, vecOpAdd, n) })
	}
}
func BenchmarkCKernelSub(b *testing.B) {
	for _, n := range sizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { benchCKernel(b, vecOpSub, n) })
	}
}
func BenchmarkCKernelMul(b *testing.B) {
	for _, n := range sizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { benchCKernel(b, vecOpMul, n) })
	}
}
func BenchmarkCKernelDot(b *testing.B) {
	for _, n := range sizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { benchCKernel(b, vecOpDot, n) })
	}
}
func BenchmarkCKernelPermute(b *testing.B) {
	for _, n := range sizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { benchCKernel(b, vecOpPermute, n) })
	}
}
func BenchmarkCKernelWhere(b *testing.B) {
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
func BenchmarkCKernelRep(b *testing.B) {
	for _, n := range sizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { benchCKernel(b, vecOpRepeat, n) })
	}
}
func BenchmarkCKernelReshape(b *testing.B) {
	for _, n := range sizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { benchCKernel(b, vecOpReshape, n) })
	}
}
func BenchmarkCKernelStack(b *testing.B) {
	for _, n := range sizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { benchCKernel(b, vecOpStack, n) })
	}
}
