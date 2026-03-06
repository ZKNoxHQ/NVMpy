package vm

import (
	"encoding/binary"
	"math/big"
	"testing"
)

// buildVecOpInput constructs a raw VECOP precompile input.
func buildVecOpInput(op string, modulus uint32, inBit, outBit, outSide uint32, lanes []uint32) []byte {
	// 5 x 32-byte header + 4*len(lanes) data
	buf := make([]byte, 160+len(lanes)*4)

	// Slot 0: op as bytes32 (left-padded with zeros, op string at end)
	opBytes := []byte(op)
	copy(buf[32-len(opBytes):32], opBytes)

	// Slot 1: modulus as uint256
	new(big.Int).SetUint64(uint64(modulus)).FillBytes(buf[32:64])
	// Slot 2: inIndexBit
	new(big.Int).SetUint64(uint64(inBit)).FillBytes(buf[64:96])
	// Slot 3: outIndexBit
	new(big.Int).SetUint64(uint64(outBit)).FillBytes(buf[96:128])
	// Slot 4: outSide
	new(big.Int).SetUint64(uint64(outSide)).FillBytes(buf[128:160])

	// Lanes: big-endian uint32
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

// TestVecOpBasicAdd tests a simple vector addition without modulus.
func TestVecOpBasicAdd(t *testing.T) {
	pc := &vecOpPrecompile{}

	// N=4, inBit=2, A=[1,2,3,4] B=[10,20,30,40]
	// With inBit=2: indices 0-3 (bit2=0) -> A, indices 4-7 (bit2=1) -> B
	lanes := []uint32{1, 2, 3, 4, 10, 20, 30, 40}
	input := buildVecOpInput("+", 0, 2, 2, 0, lanes)

	out, err := pc.Run(input)
	if err != nil {
		t.Fatal(err)
	}

	result := decodeBEOutput(out)
	// A+B = [11, 22, 33, 44], scattered to outSide=0 of outBit=2 (indices 0-3)
	expected := []uint32{11, 22, 33, 44, 10, 20, 30, 40}
	for i, v := range expected {
		if result[i] != v {
			t.Errorf("lane %d: got %d, want %d", i, result[i], v)
		}
	}
}

// TestVecOpMulMod tests modular multiplication.
func TestVecOpMulMod(t *testing.T) {
	pc := &vecOpPrecompile{}
	mod := uint32(998244353)

	// N=2, A=[500000000, 700000000], B=[3, 4]
	lanes := []uint32{500000000, 700000000, 3, 4}
	input := buildVecOpInput("*", mod, 1, 1, 0, lanes)

	out, err := pc.Run(input)
	if err != nil {
		t.Fatal(err)
	}

	result := decodeBEOutput(out)
	// 500000000*3 mod 998244353 = 1500000000 mod 998244353 = 501755647
	// 700000000*4 mod 998244353 = 2800000000 mod 998244353 = 803511294
	want0 := uint32((uint64(500000000) * 3) % uint64(mod))
	want1 := uint32((uint64(700000000) * 4) % uint64(mod))
	if result[0] != want0 {
		t.Errorf("lane 0: got %d, want %d", result[0], want0)
	}
	if result[1] != want1 {
		t.Errorf("lane 1: got %d, want %d", result[1], want1)
	}
}

// TestVecOpSubMod tests modular subtraction (wrap-around).
func TestVecOpSubMod(t *testing.T) {
	pc := &vecOpPrecompile{}
	mod := uint32(100)

	// N=2, A=[10, 50], B=[20, 30]
	// 10-20 mod 100 = 90,  50-30 mod 100 = 20
	lanes := []uint32{10, 50, 20, 30}
	input := buildVecOpInput("-", mod, 1, 1, 0, lanes)

	out, err := pc.Run(input)
	if err != nil {
		t.Fatal(err)
	}

	result := decodeBEOutput(out)
	if result[0] != 90 {
		t.Errorf("lane 0: got %d, want 90", result[0])
	}
	if result[1] != 20 {
		t.Errorf("lane 1: got %d, want 20", result[1])
	}
}

// TestVecOpDot tests dot product.
func TestVecOpDot(t *testing.T) {
	pc := &vecOpPrecompile{}

	// N=4, A=[1,2,3,4], B=[5,6,7,8]
	// dot = 1*5+2*6+3*7+4*8 = 5+12+21+32 = 70
	lanes := []uint32{1, 2, 3, 4, 5, 6, 7, 8}
	input := buildVecOpInput("dot-product", 0, 2, 2, 0, lanes)

	out, err := pc.Run(input)
	if err != nil {
		t.Fatal(err)
	}

	result := decodeBEOutput(out)
	if result[0] != 70 {
		t.Errorf("dot: got %d, want 70", result[0])
	}
}

// TestVecOpSubNoMod tests uint32 wrapping subtraction.
func TestVecOpSubNoMod(t *testing.T) {
	pc := &vecOpPrecompile{}

	// 10-20 without mod = uint32 wrap = 0xFFFFFFF6
	lanes := []uint32{10, 20}
	input := buildVecOpInput("-", 0, 0, 0, 0, lanes)

	out, err := pc.Run(input)
	if err != nil {
		t.Fatal(err)
	}

	result := decodeBEOutput(out)
	var a, b uint32 = 10, 20
	want := a - b
	if result[0] != want {
		t.Errorf("got %d (0x%X), want %d (0x%X)", result[0], result[0], want, want)
	}
}

// TestVecOpRequiredGas tests the gas model is consistent.
func TestVecOpRequiredGas(t *testing.T) {
	pc := &vecOpPrecompile{}

	// Header-only and short input should return the same base gas
	baseGas := pc.RequiredGas(make([]byte, 160))
	shortGas := pc.RequiredGas(make([]byte, 100))
	if baseGas != shortGas {
		t.Errorf("base gas mismatch: header=%d short=%d", baseGas, shortGas)
	}
	if baseGas == 0 {
		t.Error("base gas should be > 0")
	}

	// Gas should scale with number of lanes
	gas256 := pc.RequiredGas(make([]byte, 160+256*4))
	gas512 := pc.RequiredGas(make([]byte, 160+512*4))
	if gas512 <= gas256 {
		t.Errorf("gas should grow with lanes: 256L=%d, 512L=%d", gas256, gas512)
	}

	// Doubling lanes should roughly double the variable portion
	varGas256 := gas256 - baseGas
	varGas512 := gas512 - baseGas
	ratio := float64(varGas512) / float64(varGas256)
	if ratio < 1.9 || ratio > 2.1 {
		t.Errorf("gas should scale linearly: ratio=%.2f (want ~2.0)", ratio)
	}

	t.Logf("baseGas=%d, 256L=%d, 512L=%d, ratio=%.2f", baseGas, gas256, gas512, ratio)
}

// TestVecOpName verifies the Name() method.
func TestVecOpName(t *testing.T) {
	pc := &vecOpPrecompile{}
	if pc.Name() != "vecop" {
		t.Errorf("Name: got %q, want %q", pc.Name(), "vecop")
	}
}

// TestVecOpErrors tests error cases.
func TestVecOpErrors(t *testing.T) {
	pc := &vecOpPrecompile{}

	// Too short
	_, err := pc.Run(make([]byte, 100))
	if err == nil {
		t.Error("expected error for short input")
	}

	// Bad op
	input := buildVecOpInput("?", 0, 0, 0, 0, []uint32{1, 2})
	_, err = pc.Run(input)
	if err == nil {
		t.Error("expected error for unknown op")
	}

	// Odd number of lanes
	bad := make([]byte, 160+12) // 3 lanes
	copy(bad[31:32], []byte("+"))
	_, err = pc.Run(bad)
	if err == nil {
		t.Error("expected error for odd lanes")
	}
}

// TestVecOpLargeN tests with a larger vector.
func TestVecOpLargeN(t *testing.T) {
	pc := &vecOpPrecompile{}
	N := 256
	mod := uint32(998244353)

	lanes := make([]uint32, 2*N)
	for i := 0; i < N; i++ {
		lanes[i] = uint32(i * 1000)
		lanes[N+i] = uint32(i * 777 + 1)
	}

	input := buildVecOpInput("*", mod, 8, 8, 0, lanes)
	out, err := pc.Run(input)
	if err != nil {
		t.Fatal(err)
	}

	result := decodeBEOutput(out)

	// Verify a few lanes
	for _, j := range []int{0, 1, 127, 255} {
		want := uint32((uint64(lanes[j]) * uint64(lanes[N+j])) % uint64(mod))
		if result[j] != want {
			t.Errorf("lane %d: got %d, want %d", j, result[j], want)
		}
	}
}
