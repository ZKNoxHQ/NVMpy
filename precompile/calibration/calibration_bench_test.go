package vecop_bench

import (
	"testing"
)

// -----------------------------------------------------------------------
// Calibration benchmarks: sweep N for each (op, mod) to get linear fit
// -----------------------------------------------------------------------

var calibrationSizes = []int{4, 8, 16, 32, 64, 128, 256, 512, 1024, 2048, 4096}

func calibrationInBit(N int) uint32 {
	inBit := uint32(0)
	for b := uint32(1); b < 32; b++ {
		if (1 << b) > uint32(N) {
			break
		}
		if uint32(N)%(1<<b) == 0 {
			inBit = b
		}
	}
	return inBit
}

func benchCalibration(
	b *testing.B,
	fn func([]uint32, []uint32, int, uint32, uint32, uint32, int, uint32),
	N int, op int, mod uint32,
) {
	inBit := calibrationInBit(N)
	total := 2 * N
	in := make([]uint32, total)
	out := make([]uint32, total)
	fillSmall(in, 42)
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		fn(in, out, N, inBit, inBit, 0, op, mod)
	}
}

// --- PureGo sweep ---

func BenchmarkCalib_PureGo_ADD_nomod_N4(b *testing.B)    { benchCalibration(b, VecopPureGo, 4, OpAdd, 0) }
func BenchmarkCalib_PureGo_ADD_nomod_N8(b *testing.B)    { benchCalibration(b, VecopPureGo, 8, OpAdd, 0) }
func BenchmarkCalib_PureGo_ADD_nomod_N16(b *testing.B)   { benchCalibration(b, VecopPureGo, 16, OpAdd, 0) }
func BenchmarkCalib_PureGo_ADD_nomod_N32(b *testing.B)   { benchCalibration(b, VecopPureGo, 32, OpAdd, 0) }
func BenchmarkCalib_PureGo_ADD_nomod_N64(b *testing.B)   { benchCalibration(b, VecopPureGo, 64, OpAdd, 0) }
func BenchmarkCalib_PureGo_ADD_nomod_N128(b *testing.B)  { benchCalibration(b, VecopPureGo, 128, OpAdd, 0) }
func BenchmarkCalib_PureGo_ADD_nomod_N256(b *testing.B)  { benchCalibration(b, VecopPureGo, 256, OpAdd, 0) }
func BenchmarkCalib_PureGo_ADD_nomod_N512(b *testing.B)  { benchCalibration(b, VecopPureGo, 512, OpAdd, 0) }
func BenchmarkCalib_PureGo_ADD_nomod_N1024(b *testing.B) { benchCalibration(b, VecopPureGo, 1024, OpAdd, 0) }
func BenchmarkCalib_PureGo_ADD_nomod_N2048(b *testing.B) { benchCalibration(b, VecopPureGo, 2048, OpAdd, 0) }
func BenchmarkCalib_PureGo_ADD_nomod_N4096(b *testing.B) { benchCalibration(b, VecopPureGo, 4096, OpAdd, 0) }

func BenchmarkCalib_PureGo_MUL_mod_N4(b *testing.B)    { benchCalibration(b, VecopPureGo, 4, OpMul, 998244353) }
func BenchmarkCalib_PureGo_MUL_mod_N8(b *testing.B)    { benchCalibration(b, VecopPureGo, 8, OpMul, 998244353) }
func BenchmarkCalib_PureGo_MUL_mod_N16(b *testing.B)   { benchCalibration(b, VecopPureGo, 16, OpMul, 998244353) }
func BenchmarkCalib_PureGo_MUL_mod_N32(b *testing.B)   { benchCalibration(b, VecopPureGo, 32, OpMul, 998244353) }
func BenchmarkCalib_PureGo_MUL_mod_N64(b *testing.B)   { benchCalibration(b, VecopPureGo, 64, OpMul, 998244353) }
func BenchmarkCalib_PureGo_MUL_mod_N128(b *testing.B)  { benchCalibration(b, VecopPureGo, 128, OpMul, 998244353) }
func BenchmarkCalib_PureGo_MUL_mod_N256(b *testing.B)  { benchCalibration(b, VecopPureGo, 256, OpMul, 998244353) }
func BenchmarkCalib_PureGo_MUL_mod_N512(b *testing.B)  { benchCalibration(b, VecopPureGo, 512, OpMul, 998244353) }
func BenchmarkCalib_PureGo_MUL_mod_N1024(b *testing.B) { benchCalibration(b, VecopPureGo, 1024, OpMul, 998244353) }
func BenchmarkCalib_PureGo_MUL_mod_N2048(b *testing.B) { benchCalibration(b, VecopPureGo, 2048, OpMul, 998244353) }
func BenchmarkCalib_PureGo_MUL_mod_N4096(b *testing.B) { benchCalibration(b, VecopPureGo, 4096, OpMul, 998244353) }

func BenchmarkCalib_PureGo_SUB_mod_N4(b *testing.B)    { benchCalibration(b, VecopPureGo, 4, OpSub, 998244353) }
func BenchmarkCalib_PureGo_SUB_mod_N8(b *testing.B)    { benchCalibration(b, VecopPureGo, 8, OpSub, 998244353) }
func BenchmarkCalib_PureGo_SUB_mod_N16(b *testing.B)   { benchCalibration(b, VecopPureGo, 16, OpSub, 998244353) }
func BenchmarkCalib_PureGo_SUB_mod_N32(b *testing.B)   { benchCalibration(b, VecopPureGo, 32, OpSub, 998244353) }
func BenchmarkCalib_PureGo_SUB_mod_N64(b *testing.B)   { benchCalibration(b, VecopPureGo, 64, OpSub, 998244353) }
func BenchmarkCalib_PureGo_SUB_mod_N128(b *testing.B)  { benchCalibration(b, VecopPureGo, 128, OpSub, 998244353) }
func BenchmarkCalib_PureGo_SUB_mod_N256(b *testing.B)  { benchCalibration(b, VecopPureGo, 256, OpSub, 998244353) }
func BenchmarkCalib_PureGo_SUB_mod_N512(b *testing.B)  { benchCalibration(b, VecopPureGo, 512, OpSub, 998244353) }
func BenchmarkCalib_PureGo_SUB_mod_N1024(b *testing.B) { benchCalibration(b, VecopPureGo, 1024, OpSub, 998244353) }
func BenchmarkCalib_PureGo_SUB_mod_N2048(b *testing.B) { benchCalibration(b, VecopPureGo, 2048, OpSub, 998244353) }
func BenchmarkCalib_PureGo_SUB_mod_N4096(b *testing.B) { benchCalibration(b, VecopPureGo, 4096, OpSub, 998244353) }

func BenchmarkCalib_PureGo_DOT_nomod_N4(b *testing.B)    { benchCalibration(b, VecopPureGo, 4, OpDot, 0) }
func BenchmarkCalib_PureGo_DOT_nomod_N8(b *testing.B)    { benchCalibration(b, VecopPureGo, 8, OpDot, 0) }
func BenchmarkCalib_PureGo_DOT_nomod_N16(b *testing.B)   { benchCalibration(b, VecopPureGo, 16, OpDot, 0) }
func BenchmarkCalib_PureGo_DOT_nomod_N32(b *testing.B)   { benchCalibration(b, VecopPureGo, 32, OpDot, 0) }
func BenchmarkCalib_PureGo_DOT_nomod_N64(b *testing.B)   { benchCalibration(b, VecopPureGo, 64, OpDot, 0) }
func BenchmarkCalib_PureGo_DOT_nomod_N128(b *testing.B)  { benchCalibration(b, VecopPureGo, 128, OpDot, 0) }
func BenchmarkCalib_PureGo_DOT_nomod_N256(b *testing.B)  { benchCalibration(b, VecopPureGo, 256, OpDot, 0) }
func BenchmarkCalib_PureGo_DOT_nomod_N512(b *testing.B)  { benchCalibration(b, VecopPureGo, 512, OpDot, 0) }
func BenchmarkCalib_PureGo_DOT_nomod_N1024(b *testing.B) { benchCalibration(b, VecopPureGo, 1024, OpDot, 0) }
func BenchmarkCalib_PureGo_DOT_nomod_N2048(b *testing.B) { benchCalibration(b, VecopPureGo, 2048, OpDot, 0) }
func BenchmarkCalib_PureGo_DOT_nomod_N4096(b *testing.B) { benchCalibration(b, VecopPureGo, 4096, OpDot, 0) }

// --- AVX2 sweep ---

func BenchmarkCalib_AVX2_ADD_nomod_N4(b *testing.B)    { benchCalibration(b, VecopAVX2, 4, OpAdd, 0) }
func BenchmarkCalib_AVX2_ADD_nomod_N8(b *testing.B)    { benchCalibration(b, VecopAVX2, 8, OpAdd, 0) }
func BenchmarkCalib_AVX2_ADD_nomod_N16(b *testing.B)   { benchCalibration(b, VecopAVX2, 16, OpAdd, 0) }
func BenchmarkCalib_AVX2_ADD_nomod_N32(b *testing.B)   { benchCalibration(b, VecopAVX2, 32, OpAdd, 0) }
func BenchmarkCalib_AVX2_ADD_nomod_N64(b *testing.B)   { benchCalibration(b, VecopAVX2, 64, OpAdd, 0) }
func BenchmarkCalib_AVX2_ADD_nomod_N128(b *testing.B)  { benchCalibration(b, VecopAVX2, 128, OpAdd, 0) }
func BenchmarkCalib_AVX2_ADD_nomod_N256(b *testing.B)  { benchCalibration(b, VecopAVX2, 256, OpAdd, 0) }
func BenchmarkCalib_AVX2_ADD_nomod_N512(b *testing.B)  { benchCalibration(b, VecopAVX2, 512, OpAdd, 0) }
func BenchmarkCalib_AVX2_ADD_nomod_N1024(b *testing.B) { benchCalibration(b, VecopAVX2, 1024, OpAdd, 0) }
func BenchmarkCalib_AVX2_ADD_nomod_N2048(b *testing.B) { benchCalibration(b, VecopAVX2, 2048, OpAdd, 0) }
func BenchmarkCalib_AVX2_ADD_nomod_N4096(b *testing.B) { benchCalibration(b, VecopAVX2, 4096, OpAdd, 0) }

func BenchmarkCalib_AVX2_MUL_mod_N4(b *testing.B)    { benchCalibration(b, VecopAVX2, 4, OpMul, 998244353) }
func BenchmarkCalib_AVX2_MUL_mod_N8(b *testing.B)    { benchCalibration(b, VecopAVX2, 8, OpMul, 998244353) }
func BenchmarkCalib_AVX2_MUL_mod_N16(b *testing.B)   { benchCalibration(b, VecopAVX2, 16, OpMul, 998244353) }
func BenchmarkCalib_AVX2_MUL_mod_N32(b *testing.B)   { benchCalibration(b, VecopAVX2, 32, OpMul, 998244353) }
func BenchmarkCalib_AVX2_MUL_mod_N64(b *testing.B)   { benchCalibration(b, VecopAVX2, 64, OpMul, 998244353) }
func BenchmarkCalib_AVX2_MUL_mod_N128(b *testing.B)  { benchCalibration(b, VecopAVX2, 128, OpMul, 998244353) }
func BenchmarkCalib_AVX2_MUL_mod_N256(b *testing.B)  { benchCalibration(b, VecopAVX2, 256, OpMul, 998244353) }
func BenchmarkCalib_AVX2_MUL_mod_N512(b *testing.B)  { benchCalibration(b, VecopAVX2, 512, OpMul, 998244353) }
func BenchmarkCalib_AVX2_MUL_mod_N1024(b *testing.B) { benchCalibration(b, VecopAVX2, 1024, OpMul, 998244353) }
func BenchmarkCalib_AVX2_MUL_mod_N2048(b *testing.B) { benchCalibration(b, VecopAVX2, 2048, OpMul, 998244353) }
func BenchmarkCalib_AVX2_MUL_mod_N4096(b *testing.B) { benchCalibration(b, VecopAVX2, 4096, OpMul, 998244353) }

func BenchmarkCalib_AVX2_SUB_mod_N4(b *testing.B)    { benchCalibration(b, VecopAVX2, 4, OpSub, 998244353) }
func BenchmarkCalib_AVX2_SUB_mod_N8(b *testing.B)    { benchCalibration(b, VecopAVX2, 8, OpSub, 998244353) }
func BenchmarkCalib_AVX2_SUB_mod_N16(b *testing.B)   { benchCalibration(b, VecopAVX2, 16, OpSub, 998244353) }
func BenchmarkCalib_AVX2_SUB_mod_N32(b *testing.B)   { benchCalibration(b, VecopAVX2, 32, OpSub, 998244353) }
func BenchmarkCalib_AVX2_SUB_mod_N64(b *testing.B)   { benchCalibration(b, VecopAVX2, 64, OpSub, 998244353) }
func BenchmarkCalib_AVX2_SUB_mod_N128(b *testing.B)  { benchCalibration(b, VecopAVX2, 128, OpSub, 998244353) }
func BenchmarkCalib_AVX2_SUB_mod_N256(b *testing.B)  { benchCalibration(b, VecopAVX2, 256, OpSub, 998244353) }
func BenchmarkCalib_AVX2_SUB_mod_N512(b *testing.B)  { benchCalibration(b, VecopAVX2, 512, OpSub, 998244353) }
func BenchmarkCalib_AVX2_SUB_mod_N1024(b *testing.B) { benchCalibration(b, VecopAVX2, 1024, OpSub, 998244353) }
func BenchmarkCalib_AVX2_SUB_mod_N2048(b *testing.B) { benchCalibration(b, VecopAVX2, 2048, OpSub, 998244353) }
func BenchmarkCalib_AVX2_SUB_mod_N4096(b *testing.B) { benchCalibration(b, VecopAVX2, 4096, OpSub, 998244353) }

func BenchmarkCalib_AVX2_DOT_nomod_N4(b *testing.B)    { benchCalibration(b, VecopAVX2, 4, OpDot, 0) }
func BenchmarkCalib_AVX2_DOT_nomod_N8(b *testing.B)    { benchCalibration(b, VecopAVX2, 8, OpDot, 0) }
func BenchmarkCalib_AVX2_DOT_nomod_N16(b *testing.B)   { benchCalibration(b, VecopAVX2, 16, OpDot, 0) }
func BenchmarkCalib_AVX2_DOT_nomod_N32(b *testing.B)   { benchCalibration(b, VecopAVX2, 32, OpDot, 0) }
func BenchmarkCalib_AVX2_DOT_nomod_N64(b *testing.B)   { benchCalibration(b, VecopAVX2, 64, OpDot, 0) }
func BenchmarkCalib_AVX2_DOT_nomod_N128(b *testing.B)  { benchCalibration(b, VecopAVX2, 128, OpDot, 0) }
func BenchmarkCalib_AVX2_DOT_nomod_N256(b *testing.B)  { benchCalibration(b, VecopAVX2, 256, OpDot, 0) }
func BenchmarkCalib_AVX2_DOT_nomod_N512(b *testing.B)  { benchCalibration(b, VecopAVX2, 512, OpDot, 0) }
func BenchmarkCalib_AVX2_DOT_nomod_N1024(b *testing.B) { benchCalibration(b, VecopAVX2, 1024, OpDot, 0) }
func BenchmarkCalib_AVX2_DOT_nomod_N2048(b *testing.B) { benchCalibration(b, VecopAVX2, 2048, OpDot, 0) }
func BenchmarkCalib_AVX2_DOT_nomod_N4096(b *testing.B) { benchCalibration(b, VecopAVX2, 4096, OpDot, 0) }
