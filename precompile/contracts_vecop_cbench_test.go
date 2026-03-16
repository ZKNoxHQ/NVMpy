package vm

import (
	"fmt"
	"testing"
)

// ═══════════════════════════════════════════════════════════════════════
//  C/AVX2 kernel benchmarks — via Go wrapper, no parsing overhead
// ═══════════════════════════════════════════════════════════════════════

func cBench(b *testing.B, op int, mod uint32, N int) {
	bit := uint32(0)
	for tmp := N; tmp > 1; tmp >>= 1 {
		bit++
	}
	in := make([]uint32, 2*N)
	out := make([]uint32, 2*N)
	for i := range in {
		in[i] = uint32((i*37 + 5) % 12289)
	}
	if op == vecOpPermute {
		for i := 0; i < N; i++ {
			in[i] = uint32(N - 1 - i)
		}
	}
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		vecOpCKernel(in, out, N, bit, bit, 0, op, mod)
	}
}

func cBenchWhere(b *testing.B, N int) {
	bit := uint32(0)
	for tmp := N; tmp > 1; tmp >>= 1 {
		bit++
	}
	in := make([]uint32, 2*N)
	out := make([]uint32, 2*N)
	for i := range in {
		in[i] = uint32((i*37 + 5) % 12289)
	}
	mask := make([]byte, 32)
	for i := range mask {
		mask[i] = 0x55
	}
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		vecOpCWhere(in, out, N, bit, bit, 0, mask)
	}
}

func BenchmarkCKernelAdd(b *testing.B) {
	for _, n := range benchSizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { cBench(b, vecOpAdd, 12289, n) })
	}
}

func BenchmarkCKernelSub(b *testing.B) {
	for _, n := range benchSizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { cBench(b, vecOpSub, 12289, n) })
	}
}

func BenchmarkCKernelMul(b *testing.B) {
	for _, n := range benchSizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { cBench(b, vecOpMul, 12289, n) })
	}
}

func BenchmarkCKernelDot(b *testing.B) {
	for _, n := range benchSizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { cBench(b, vecOpDot, 12289, n) })
	}
}

func BenchmarkCKernelPermute(b *testing.B) {
	for _, n := range benchSizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { cBench(b, vecOpPermute, 0, n) })
	}
}

func BenchmarkCKernelWhere(b *testing.B) {
	for _, n := range benchSizes {
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) { cBenchWhere(b, n) })
	}
}

func BenchmarkCKernelRepeat(b *testing.B) {
	for _, n := range benchSizes {
		for _, k := range []int{2, 64} {
			if k > n {
				continue
			}
			b.Run(fmt.Sprintf("N=%d/K=%d", n, k), func(b *testing.B) {
				cBench(b, vecOpRepeat, uint32(k), n)
			})
		}
	}
}

func BenchmarkCKernelReshape(b *testing.B) {
	for _, n := range benchSizes {
		k := 4
		if k > n {
			k = 2
		}
		b.Run(fmt.Sprintf("N=%d", n), func(b *testing.B) {
			cBench(b, vecOpReshape, uint32(k), n)
		})
	}
}
