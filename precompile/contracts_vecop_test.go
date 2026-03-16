package vm

import (
	"encoding/binary"
	"math/big"
	"testing"
)

// ═══════════════════════════════════════════════════════════════════════
//  Helpers
// ═══════════════════════════════════════════════════════════════════════

func buildVecOpInput(op string, modulus uint32, inBit, outBit, outSide uint32, lanes []uint32) []byte {
	buf := make([]byte, 160+len(lanes)*4)
	opBytes := []byte(op)
	copy(buf[32-len(opBytes):32], opBytes)
	new(big.Int).SetUint64(uint64(modulus)).FillBytes(buf[32:64])
	new(big.Int).SetUint64(uint64(inBit)).FillBytes(buf[64:96])
	new(big.Int).SetUint64(uint64(outBit)).FillBytes(buf[96:128])
	new(big.Int).SetUint64(uint64(outSide)).FillBytes(buf[128:160])
	for i, v := range lanes {
		binary.BigEndian.PutUint32(buf[160+i*4:], v)
	}
	return buf
}

// buildWhereInput puts the raw 32-byte mask in slot 1 (bytes 32..63).
func buildWhereInput(mask [32]byte, inBit, outBit, outSide uint32, lanes []uint32) []byte {
	buf := make([]byte, 160+len(lanes)*4)
	buf[31] = 'W'
	copy(buf[32:64], mask[:])
	new(big.Int).SetUint64(uint64(inBit)).FillBytes(buf[64:96])
	new(big.Int).SetUint64(uint64(outBit)).FillBytes(buf[96:128])
	new(big.Int).SetUint64(uint64(outSide)).FillBytes(buf[128:160])
	for i, v := range lanes {
		binary.BigEndian.PutUint32(buf[160+i*4:], v)
	}
	return buf
}

func decodeBEOutput(data []byte) []uint32 {
	n := len(data) / 4
	out := make([]uint32, n)
	for i := 0; i < n; i++ {
		out[i] = binary.BigEndian.Uint32(data[i*4:])
	}
	return out
}

func runPC(t *testing.T, input []byte) []uint32 {
	t.Helper()
	pc := &vecOpPrecompile{}
	out, err := pc.Run(input)
	if err != nil {
		t.Fatal(err)
	}
	return decodeBEOutput(out)
}

func assertEq(t *testing.T, label string, got, want uint32) {
	t.Helper()
	if got != want {
		t.Errorf("%s: got %d (0x%X), want %d (0x%X)", label, got, got, want, want)
	}
}

// ═══════════════════════════════════════════════════════════════════════
//  ADD
// ═══════════════════════════════════════════════════════════════════════

func TestVecOpBasicAdd(t *testing.T) {
	lanes := []uint32{1, 2, 3, 4, 10, 20, 30, 40}
	r := runPC(t, buildVecOpInput("+", 0, 2, 2, 0, lanes))
	for i, want := range []uint32{11, 22, 33, 44, 10, 20, 30, 40} {
		assertEq(t, "add", r[i], want)
	}
}

func TestVecOpAddMod(t *testing.T) {
	mod := uint32(100)
	lanes := []uint32{90, 80, 20, 30}
	r := runPC(t, buildVecOpInput("+", mod, 1, 1, 0, lanes))
	assertEq(t, "addmod0", r[0], 10) // (90+20)%100
	assertEq(t, "addmod1", r[1], 10) // (80+30)%100
}

// ═══════════════════════════════════════════════════════════════════════
//  SUB
// ═══════════════════════════════════════════════════════════════════════

func TestVecOpSubMod(t *testing.T) {
	lanes := []uint32{10, 50, 20, 30}
	r := runPC(t, buildVecOpInput("-", 100, 1, 1, 0, lanes))
	assertEq(t, "sub0", r[0], 90) // 10-20 mod 100
	assertEq(t, "sub1", r[1], 20) // 50-30 mod 100
}

func TestVecOpSubNoMod(t *testing.T) {
	lanes := []uint32{10, 20}
	r := runPC(t, buildVecOpInput("-", 0, 0, 0, 0, lanes))
	var a, b uint32 = 10, 20
	assertEq(t, "sub_wrap", r[0], a-b)
}

// ═══════════════════════════════════════════════════════════════════════
//  MUL
// ═══════════════════════════════════════════════════════════════════════

func TestVecOpMulMod(t *testing.T) {
	mod := uint32(998244353)
	lanes := []uint32{500000000, 700000000, 3, 4}
	r := runPC(t, buildVecOpInput("*", mod, 1, 1, 0, lanes))
	assertEq(t, "mul0", r[0], uint32((uint64(500000000)*3)%uint64(mod)))
	assertEq(t, "mul1", r[1], uint32((uint64(700000000)*4)%uint64(mod)))
}

func TestVecOpMulNoMod(t *testing.T) {
	lanes := []uint32{100000, 200000, 3, 4}
	r := runPC(t, buildVecOpInput("*", 0, 1, 1, 0, lanes))
	assertEq(t, "mul0", r[0], 300000)
	assertEq(t, "mul1", r[1], 800000)
}

// ═══════════════════════════════════════════════════════════════════════
//  DOT
// ═══════════════════════════════════════════════════════════════════════

func TestVecOpDot(t *testing.T) {
	lanes := []uint32{1, 2, 3, 4, 5, 6, 7, 8}
	r := runPC(t, buildVecOpInput("dot-product", 0, 2, 2, 0, lanes))
	assertEq(t, "dot", r[0], 70) // 1*5+2*6+3*7+4*8
}

func TestVecOpDotMod(t *testing.T) {
	lanes := []uint32{1000000, 2000000, 3000000, 4000000}
	r := runPC(t, buildVecOpInput("dot-product", 997, 1, 1, 0, lanes))
	// (1000000*3000000 + 2000000*4000000) mod 997
	dot := (uint64(1000000)*uint64(3000000) + uint64(2000000)*uint64(4000000)) % 997
	assertEq(t, "dotmod", r[0], uint32(dot))
}

// ═══════════════════════════════════════════════════════════════════════
//  PERMUTE
// ═══════════════════════════════════════════════════════════════════════

func TestVecOpPermuteIdentity(t *testing.T) {
	lanes := []uint32{0, 1, 2, 3, 10, 20, 30, 40}
	r := runPC(t, buildVecOpInput("P", 0, 2, 2, 0, lanes))
	for i, want := range []uint32{10, 20, 30, 40} {
		assertEq(t, "pid", r[i], want)
	}
}

func TestVecOpPermuteReverse(t *testing.T) {
	lanes := []uint32{3, 2, 1, 0, 10, 20, 30, 40}
	r := runPC(t, buildVecOpInput("P", 0, 2, 2, 0, lanes))
	for i, want := range []uint32{40, 30, 20, 10} {
		assertEq(t, "prev", r[i], want)
	}
}

func TestVecOpPermuteArbitrary(t *testing.T) {
	lanes := []uint32{2, 0, 3, 1, 100, 200, 300, 400}
	r := runPC(t, buildVecOpInput("P", 0, 2, 2, 0, lanes))
	for i, want := range []uint32{300, 100, 400, 200} {
		assertEq(t, "parb", r[i], want)
	}
}

func TestVecOpPermuteOOB(t *testing.T) {
	lanes := []uint32{0, 99, 1, 2, 10, 20, 30, 40}
	r := runPC(t, buildVecOpInput("P", 0, 2, 2, 0, lanes))
	assertEq(t, "oob0", r[0], 10)
	assertEq(t, "oob1", r[1], 0) // out-of-bounds → 0
	assertEq(t, "oob2", r[2], 20)
	assertEq(t, "oob3", r[3], 30)
}

func TestVecOpPermuteBroadcast(t *testing.T) {
	lanes := []uint32{2, 2, 2, 2, 10, 20, 30, 40}
	r := runPC(t, buildVecOpInput("P", 0, 2, 2, 0, lanes))
	for i := 0; i < 4; i++ {
		assertEq(t, "pbc", r[i], 30)
	}
}

func TestVecOpPermuteLargeReverse(t *testing.T) {
	N := 256
	lanes := make([]uint32, 2*N)
	for i := 0; i < N; i++ {
		lanes[i] = uint32(N - 1 - i)
		lanes[N+i] = uint32(i)
	}
	r := runPC(t, buildVecOpInput("P", 0, 8, 8, 0, lanes))
	for j := 0; j < N; j++ {
		assertEq(t, "plarge", r[j], uint32(N-1-j))
	}
}

func TestVecOpPermuteScatterSide1(t *testing.T) {
	lanes := []uint32{1, 0, 3, 2, 10, 20, 30, 40}
	r := runPC(t, buildVecOpInput("P", 0, 2, 2, 1, lanes))
	// side0 preserved: original lanes[0..3]
	assertEq(t, "ps0", r[0], 1)
	assertEq(t, "ps1", r[1], 0)
	assertEq(t, "ps2", r[2], 3)
	assertEq(t, "ps3", r[3], 2)
	// side1 = C = B[A] = [20,10,40,30]
	assertEq(t, "ps4", r[4], 20)
	assertEq(t, "ps5", r[5], 10)
	assertEq(t, "ps6", r[6], 40)
	assertEq(t, "ps7", r[7], 30)
}

// ═══════════════════════════════════════════════════════════════════════
//  WHERE
// ═══════════════════════════════════════════════════════════════════════

func TestVecOpWhereAllA(t *testing.T) {
	// mask = 0 → all from A
	var mask [32]byte
	lanes := []uint32{10, 20, 30, 40, 50, 60, 70, 80}
	r := runPC(t, buildWhereInput(mask, 2, 2, 0, lanes))
	for i, want := range []uint32{10, 20, 30, 40} {
		assertEq(t, "wallA", r[i], want)
	}
}

func TestVecOpWhereAllB(t *testing.T) {
	// mask byte 0 = 0xF0: bits 7,6,5,4 = 1 → elements 0,1,2,3 from B
	var mask [32]byte
	mask[0] = 0xF0
	lanes := []uint32{10, 20, 30, 40, 50, 60, 70, 80}
	r := runPC(t, buildWhereInput(mask, 2, 2, 0, lanes))
	for i, want := range []uint32{50, 60, 70, 80} {
		assertEq(t, "wallB", r[i], want)
	}
}

func TestVecOpWhereMixed(t *testing.T) {
	// mask = [0,1,1,0]: byte 0 bits 7,6,5,4 = 0,1,1,0 = 0x60
	var mask [32]byte
	mask[0] = 0x60
	lanes := []uint32{10, 20, 30, 40, 50, 60, 70, 80}
	r := runPC(t, buildWhereInput(mask, 2, 2, 0, lanes))
	assertEq(t, "wm0", r[0], 10) // mask=0 → A
	assertEq(t, "wm1", r[1], 60) // mask=1 → B
	assertEq(t, "wm2", r[2], 70) // mask=1 → B
	assertEq(t, "wm3", r[3], 40) // mask=0 → A
}

func TestVecOpWhereAlternating(t *testing.T) {
	// mask = [1,0,1,0]: byte 0 bits 7,6,5,4 = 1,0,1,0 = 0xA0
	var mask [32]byte
	mask[0] = 0xA0
	lanes := []uint32{10, 20, 30, 40, 50, 60, 70, 80}
	r := runPC(t, buildWhereInput(mask, 2, 2, 0, lanes))
	assertEq(t, "wa0", r[0], 50) // B
	assertEq(t, "wa1", r[1], 20) // A
	assertEq(t, "wa2", r[2], 70) // B
	assertEq(t, "wa3", r[3], 40) // A
}

func TestVecOpWhereScatterSide1(t *testing.T) {
	// outSide=1: C written to side1, side0 preserved
	var mask [32]byte
	mask[0] = 0x60 // [0,1,1,0]
	lanes := []uint32{10, 20, 30, 40, 50, 60, 70, 80}
	r := runPC(t, buildWhereInput(mask, 2, 2, 1, lanes))
	// side0 preserved
	assertEq(t, "ws0", r[0], 10)
	assertEq(t, "ws1", r[1], 20)
	assertEq(t, "ws2", r[2], 30)
	assertEq(t, "ws3", r[3], 40)
	// side1 = C = [A[0]=10, B[1]=60, B[2]=70, A[3]=40]
	assertEq(t, "ws4", r[4], 10)
	assertEq(t, "ws5", r[5], 60)
	assertEq(t, "ws6", r[6], 70)
	assertEq(t, "ws7", r[7], 40)
}

func TestVecOpWhereLarge(t *testing.T) {
	// N=128: first 64 from B, next 64 from A
	N := 128
	lanes := make([]uint32, 2*N)
	for i := 0; i < N; i++ {
		lanes[i] = uint32(i)
		lanes[N+i] = uint32(1000 + i)
	}
	// mask: first 64 bits = 1 (bytes 0..7 = 0xFF), rest = 0
	var mask [32]byte
	for i := 0; i < 8; i++ {
		mask[i] = 0xFF
	}
	r := runPC(t, buildWhereInput(mask, 7, 7, 0, lanes))
	for j := 0; j < 64; j++ {
		assertEq(t, "wl_b", r[j], uint32(1000+j))
	}
	for j := 64; j < N; j++ {
		assertEq(t, "wl_a", r[j], uint32(j))
	}
}

func TestVecOpWhereBitInterleaved(t *testing.T) {
	// inBit=0: A = even positions, B = odd positions
	// N=4: lanes[0,2,4,6] = A, lanes[1,3,5,7] = B
	lanes := []uint32{10, 11, 30, 31, 50, 51, 70, 71}
	// mask = [0,1,0,1]: byte 0 bits 7,6,5,4 = 0,1,0,1 = 0x50
	var mask [32]byte
	mask[0] = 0x50
	r := runPC(t, buildWhereInput(mask, 0, 0, 0, lanes))
	// C[0]=A[0]=10 (mask=0), C[1]=B[1]=31 (mask=1), C[2]=A[2]=50 (mask=0), C[3]=B[3]=71 (mask=1)
	// outSide=0 → written to even positions
	assertEq(t, "wbi0", r[0], 10)
	assertEq(t, "wbi2", r[2], 31)
	assertEq(t, "wbi4", r[4], 50)
	assertEq(t, "wbi6", r[6], 71)
	// odd positions preserved
	assertEq(t, "wbi1", r[1], 11)
	assertEq(t, "wbi3", r[3], 31)
}

func TestVecOpWhereNTTMergePattern(t *testing.T) {
	// NTT merge: N=512, bit_s=2 pattern. Mask tiles at 256.
	// For each element j: take A[j] if bit2=0, B[j] if bit2=1.
	N := 512
	lanes := make([]uint32, 2*N)
	for i := 0; i < N; i++ {
		lanes[i] = uint32(i)         // A
		lanes[N+i] = uint32(1000+i)  // B
	}
	// Mask for s=2: 0x0F repeated (4 zeros, 4 ones per byte)
	var mask [32]byte
	for i := 0; i < 32; i++ {
		mask[i] = 0x0F
	}
	r := runPC(t, buildWhereInput(mask, 9, 9, 0, lanes))
	// Verify: for j=0..511, if (j>>2)&1==0 → A[j]=j, else B[j]=1000+j
	for j := 0; j < N; j++ {
		var want uint32
		if (j>>2)&1 == 0 {
			want = uint32(j)
		} else {
			want = uint32(1000 + j)
		}
		assertEq(t, "ntt_merge", r[j], want)
	}
}

func TestVecOpWhereTiledN512(t *testing.T) {
	// N=512, alternating mask (s=0). Verifies tiling works for N>256.
	N := 512
	lanes := make([]uint32, 2*N)
	for i := 0; i < N; i++ {
		lanes[i] = uint32(i * 10)          // A
		lanes[N+i] = uint32(i*10 + 5)      // B
	}
	// Mask s=0: 0x55 repeated (alternating)
	var mask [32]byte
	for i := 0; i < 32; i++ {
		mask[i] = 0x55
	}
	r := runPC(t, buildWhereInput(mask, 9, 9, 0, lanes))
	for j := 0; j < N; j++ {
		var want uint32
		if j%2 == 0 {
			want = uint32(j * 10) // mask=0 → A
		} else {
			want = uint32(j*10 + 5) // mask=1 → B
		}
		assertEq(t, "tiled512", r[j], want)
	}
}

// ═══════════════════════════════════════════════════════════════════════
//  SCATTER tests (outSide/outBit variations for arithmetic ops)
// ═══════════════════════════════════════════════════════════════════════

func TestVecOpScatterDifferentBits(t *testing.T) {
	// inBit=0, outBit=1: gather by bit0, scatter by bit1
	lanes := []uint32{10, 20, 30, 40}
	// inBit=0: A = even indices = [10, 30], B = odd indices = [20, 40]
	// C = A + B = [30, 70]
	// outBit=1, outSide=0: write C to positions where bit1=0 = {0,1}
	r := runPC(t, buildVecOpInput("+", 0, 0, 1, 0, lanes))
	assertEq(t, "scatter0", r[0], 30) // C[0]
	assertEq(t, "scatter1", r[1], 70) // C[1]
	// positions where bit1=1 = {2,3} preserved from input
	assertEq(t, "scatter2", r[2], 30)
	assertEq(t, "scatter3", r[3], 40)
}

// ═══════════════════════════════════════════════════════════════════════
//  LARGE N
// ═══════════════════════════════════════════════════════════════════════

func TestVecOpLargeAddMod(t *testing.T) {
	N := 256
	mod := uint32(12289)
	lanes := make([]uint32, 2*N)
	for i := 0; i < N; i++ {
		lanes[i] = uint32((i*37 + 5) % int(mod))
		lanes[N+i] = uint32((i*73 + 11) % int(mod))
	}
	r := runPC(t, buildVecOpInput("+", mod, 8, 8, 0, lanes))
	for j := 0; j < N; j++ {
		want := uint32((uint64(lanes[j]) + uint64(lanes[N+j])) % uint64(mod))
		assertEq(t, "ladd", r[j], want)
	}
}

func TestVecOpLargeMulMod(t *testing.T) {
	N := 256
	mod := uint32(998244353)
	lanes := make([]uint32, 2*N)
	for i := 0; i < N; i++ {
		lanes[i] = uint32(i * 1000)
		lanes[N+i] = uint32(i*777 + 1)
	}
	r := runPC(t, buildVecOpInput("*", mod, 8, 8, 0, lanes))
	for _, j := range []int{0, 1, 127, 255} {
		want := uint32((uint64(lanes[j]) * uint64(lanes[N+j])) % uint64(mod))
		assertEq(t, "lmul", r[j], want)
	}
}

// ═══════════════════════════════════════════════════════════════════════
//  ERROR CASES
// ═══════════════════════════════════════════════════════════════════════

func TestVecOpErrors(t *testing.T) {
	pc := &vecOpPrecompile{}

	// Too short
	if _, err := pc.Run(make([]byte, 100)); err == nil {
		t.Error("expected error for short input")
	}

	// Bad op
	if _, err := pc.Run(buildVecOpInput("?", 0, 0, 0, 0, []uint32{1, 2})); err == nil {
		t.Error("expected error for unknown op")
	}

	// Odd lanes
	bad := make([]byte, 160+12)
	bad[31] = '+'
	if _, err := pc.Run(bad); err == nil {
		t.Error("expected error for odd lanes")
	}

	// PERMUTE with nonzero modulus
	if _, err := pc.Run(buildVecOpInput("P", 42, 1, 1, 0, []uint32{0, 1, 10, 20})); err == nil {
		t.Error("expected error for PERMUTE with modulus")
	}

	// outSide > 1
	bad2 := buildVecOpInput("+", 0, 0, 0, 0, []uint32{1, 2})
	new(big.Int).SetUint64(2).FillBytes(bad2[128:160])
	if _, err := pc.Run(bad2); err == nil {
		t.Error("expected error for outSide=2")
	}
}

// ═══════════════════════════════════════════════════════════════════════
//  GAS MODEL
// ═══════════════════════════════════════════════════════════════════════

func TestVecOpRequiredGas(t *testing.T) {
	pc := &vecOpPrecompile{}

	baseGas := pc.RequiredGas(make([]byte, 160))
	if baseGas == 0 {
		t.Error("base gas should be > 0")
	}

	gas256 := pc.RequiredGas(make([]byte, 160+256*4))
	gas512 := pc.RequiredGas(make([]byte, 160+512*4))
	if gas512 <= gas256 {
		t.Errorf("gas should grow: 256L=%d, 512L=%d", gas256, gas512)
	}

	ratio := float64(gas512-baseGas) / float64(gas256-baseGas)
	if ratio < 1.9 || ratio > 2.1 {
		t.Errorf("gas ratio=%.2f (want ~2.0)", ratio)
	}
}

func TestVecOpName(t *testing.T) {
	pc := &vecOpPrecompile{}
	if pc.Name() != "vecop" {
		t.Errorf("Name: got %q, want %q", pc.Name(), "vecop")
	}
}

// ═══════════════════════════════════════════════════════════════════════
//  REPEAT
// ═══════════════════════════════════════════════════════════════════════

func TestVecOpRepeatK1(t *testing.T) {
	// K=1, N=4: all elements = A[0]
	lanes := []uint32{42, 0, 0, 0, 99, 99, 99, 99}
	r := runPC(t, buildVecOpInput("R", 1, 2, 2, 0, lanes))
	for i := 0; i < 4; i++ {
		assertEq(t, "rk1", r[i], 42)
	}
}

func TestVecOpRepeatK2N4(t *testing.T) {
	// K=2, N=4: [a,a,b,b]
	lanes := []uint32{10, 20, 0, 0, 0, 0, 0, 0}
	r := runPC(t, buildVecOpInput("R", 2, 2, 2, 0, lanes))
	assertEq(t, "rk2_0", r[0], 10)
	assertEq(t, "rk2_1", r[1], 10)
	assertEq(t, "rk2_2", r[2], 20)
	assertEq(t, "rk2_3", r[3], 20)
}

func TestVecOpRepeatK4N4(t *testing.T) {
	// K=N=4: identity
	lanes := []uint32{10, 20, 30, 40, 0, 0, 0, 0}
	r := runPC(t, buildVecOpInput("R", 4, 2, 2, 0, lanes))
	assertEq(t, "rid0", r[0], 10)
	assertEq(t, "rid1", r[1], 20)
	assertEq(t, "rid2", r[2], 30)
	assertEq(t, "rid3", r[3], 40)
}

func TestVecOpRepeatK2N8(t *testing.T) {
	// K=2, N=8: [a×4, b×4]
	lanes := make([]uint32, 16)
	lanes[0] = 100
	lanes[1] = 200
	r := runPC(t, buildVecOpInput("R", 2, 3, 3, 0, lanes))
	for j := 0; j < 4; j++ {
		assertEq(t, "rk2n8_a", r[j], 100)
	}
	for j := 4; j < 8; j++ {
		assertEq(t, "rk2n8_b", r[j], 200)
	}
}

func TestVecOpRepeatLargeK4N256(t *testing.T) {
	// K=4, N=256: each of 4 values repeated 64 times
	N := 256
	lanes := make([]uint32, 2*N)
	lanes[0] = 1000
	lanes[1] = 2000
	lanes[2] = 3000
	lanes[3] = 4000
	r := runPC(t, buildVecOpInput("R", 4, 8, 8, 0, lanes))
	for j := 0; j < 64; j++ {
		assertEq(t, "rl_0", r[j], 1000)
	}
	for j := 64; j < 128; j++ {
		assertEq(t, "rl_1", r[j], 2000)
	}
	for j := 128; j < 192; j++ {
		assertEq(t, "rl_2", r[j], 3000)
	}
	for j := 192; j < 256; j++ {
		assertEq(t, "rl_3", r[j], 4000)
	}
}

func TestVecOpRepeatScatterSide1(t *testing.T) {
	lanes := []uint32{42, 0, 0, 0, 99, 99, 99, 99}
	r := runPC(t, buildVecOpInput("R", 1, 2, 2, 1, lanes))
	// side0 preserved
	assertEq(t, "rs_0", r[0], 42)
	assertEq(t, "rs_1", r[1], 0)
	// side1 = C = [42,42,42,42]
	assertEq(t, "rs_4", r[4], 42)
	assertEq(t, "rs_5", r[5], 42)
	assertEq(t, "rs_6", r[6], 42)
	assertEq(t, "rs_7", r[7], 42)
}

func TestVecOpRepeatNTTPattern(t *testing.T) {
	// NTT zeta BUILD: K=2 values [1, zeta], N=512
	// Produces [1×256, zeta×256] = exactly zeta_ext for s=8
	N := 512
	lanes := make([]uint32, 2*N)
	lanes[0] = 1
	lanes[1] = 1479 // zetas[1]
	r := runPC(t, buildVecOpInput("R", 2, 9, 9, 0, lanes))
	for j := 0; j < 256; j++ {
		assertEq(t, "ntt_ones", r[j], 1)
	}
	for j := 256; j < 512; j++ {
		assertEq(t, "ntt_zeta", r[j], 1479)
	}
}

// ═══════════════════════════════════════════════════════════════════════
//  RESHAPE: transpose reshape(K, N/K) → flatten
// ═══════════════════════════════════════════════════════════════════════

func TestVecOpReshapeK2(t *testing.T) {
	// N=8, K=2: reshape(2,4).T.flatten()
	// [a,b,c,d, e,f,g,h] → [[a,b,c,d],[e,f,g,h]] → T → [a,e,b,f,c,g,d,h]
	lanes := []uint32{10, 20, 30, 40, 50, 60, 70, 80, 0, 0, 0, 0, 0, 0, 0, 0}
	r := runPC(t, buildVecOpInput("H", 2, 3, 3, 0, lanes))
	expect := []uint32{10, 50, 20, 60, 30, 70, 40, 80}
	for i, e := range expect {
		assertEq(t, "reshape_k2", r[i], e)
	}
}

func TestVecOpReshapeK4(t *testing.T) {
	// N=8, K=4: reshape(4,2).T.flatten()
	// [a,b,c,d,e,f,g,h] → [[a,b],[c,d],[e,f],[g,h]] → T → [a,c,e,g,b,d,f,h]
	lanes := []uint32{10, 20, 30, 40, 50, 60, 70, 80, 0, 0, 0, 0, 0, 0, 0, 0}
	r := runPC(t, buildVecOpInput("H", 4, 3, 3, 0, lanes))
	expect := []uint32{10, 30, 50, 70, 20, 40, 60, 80}
	for i, e := range expect {
		assertEq(t, "reshape_k4", r[i], e)
	}
}

func TestVecOpReshapeIdentity(t *testing.T) {
	// K=1 → invalid, falls back to K=N (identity)
	lanes := []uint32{1, 2, 3, 4, 0, 0, 0, 0}
	r := runPC(t, buildVecOpInput("H", 1, 2, 2, 0, lanes))
	for i := 0; i < 4; i++ {
		assertEq(t, "reshape_id", r[i], uint32(i+1))
	}
}

func TestVecOpReshapeRoundtrip(t *testing.T) {
	// reshape(K, N/K).T then reshape(N/K, K).T = identity
	N := 16
	K := uint32(4)
	lanes := make([]uint32, 2*N)
	for i := 0; i < N; i++ {
		lanes[i] = uint32(i + 1)
	}
	// First reshape: K=4
	r1 := runPC(t, buildVecOpInput("H", K, 4, 4, 0, lanes))
	// Second reshape: K=N/K=4 → back to original
	lanes2 := make([]uint32, 2*N)
	copy(lanes2[:N], r1[:N])
	r2 := runPC(t, buildVecOpInput("H", uint32(N)/K, 4, 4, 0, lanes2))
	for i := 0; i < N; i++ {
		assertEq(t, "reshape_rt", r2[i], uint32(i+1))
	}
}

func TestVecOpReshapeLargeN(t *testing.T) {
	// N=512, K=8: reshape(8, 64).T.flatten()
	N := 512
	K := uint32(8)
	lanes := make([]uint32, 2*N)
	for i := 0; i < N; i++ {
		lanes[i] = uint32(i)
	}
	r := runPC(t, buildVecOpInput("H", K, 9, 9, 0, lanes))
	cols := N / int(K) // 64
	for j := 0; j < N; j++ {
		expect := uint32((j%int(K))*cols + j/int(K))
		assertEq(t, "reshape_512", r[j], expect)
	}
}
