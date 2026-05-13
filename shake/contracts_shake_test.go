// contracts_shake_test.go — SHAKE-256 precompile tests + 3-way benchmarks

package vm

import (
	"encoding/hex"
	"math/big"
	"testing"

	"golang.org/x/crypto/sha3"
)

func makeShakeInput(mode, outLen int, data []byte) []byte {
	input := make([]byte, 64+len(data))
	modeBytes := big.NewInt(int64(mode)).Bytes()
	copy(input[32-len(modeBytes):32], modeBytes)
	outBytes := big.NewInt(int64(outLen)).Bytes()
	copy(input[64-len(outBytes):64], outBytes)
	copy(input[64:], data)
	return input
}

// ═══════════════════════════════════════════════════════════════════
//  NIST FIPS 202 Reference Vectors — SHAKE-256
// ═══════════════════════════════════════════════════════════════════

func TestShake256Empty(t *testing.T) {
	pc := &shakePrecompile{}
	out, err := pc.Run(makeShakeInput(256, 32, nil))
	if err != nil {
		t.Fatal(err)
	}
	want := "46b9dd2b0ba88d13233b3feb743eeb243fcd52ea62b81b82b50c27646ed5762f"
	if got := hex.EncodeToString(out); got != want {
		t.Errorf("SHAKE-256('')\n  got  %s\n  want %s", got, want)
	}
}

func TestShake256Abc(t *testing.T) {
	pc := &shakePrecompile{}
	out, err := pc.Run(makeShakeInput(256, 32, []byte("abc")))
	if err != nil {
		t.Fatal(err)
	}
	want := "483366601360a8771c6863080cc4114d8db44530f8f1e1ee4f94ea37e78b5739"
	if got := hex.EncodeToString(out); got != want {
		t.Errorf("SHAKE-256('abc')\n  got  %s\n  want %s", got, want)
	}
}

func TestShake256Nist448(t *testing.T) {
	pc := &shakePrecompile{}
	msg := []byte("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")
	out, err := pc.Run(makeShakeInput(256, 32, msg))
	if err != nil {
		t.Fatal(err)
	}
	want := "4d8c2dd2435a0128eefbb8c36f6f87133a7911e18d979ee1ae6be5d4fd2e3329"
	if got := hex.EncodeToString(out); got != want {
		t.Errorf("SHAKE-256(448bit)\n  got  %s\n  want %s", got, want)
	}
}

func TestShake256Nist896(t *testing.T) {
	pc := &shakePrecompile{}
	msg := []byte("abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu")
	out, err := pc.Run(makeShakeInput(256, 32, msg))
	if err != nil {
		t.Fatal(err)
	}
	want := "98be04516c04cc73593fef3ed0352ea9f6443942d6950e29a372a681c3deaf45"
	if got := hex.EncodeToString(out); got != want {
		t.Errorf("SHAKE-256(896bit)\n  got  %s\n  want %s", got, want)
	}
}

func TestShake256Extended64(t *testing.T) {
	pc := &shakePrecompile{}
	out, err := pc.Run(makeShakeInput(256, 64, nil))
	if err != nil {
		t.Fatal(err)
	}
	want0 := "46b9dd2b0ba88d13233b3feb743eeb243fcd52ea62b81b82b50c27646ed5762f"
	want1 := "d75dc4ddd8c0f200cb05019d67b592f6fc821c49479ab48640292eacb3b7c4be"
	got := hex.EncodeToString(out)
	if got[:64] != want0 || got[64:] != want1 {
		t.Errorf("SHAKE-256('',64)\n  got  %s\n  want %s%s", got, want0, want1)
	}
}

// ═══════════════════════════════════════════════════════════════════
//  XOF + Consistency Tests
// ═══════════════════════════════════════════════════════════════════

func TestShake256XofPrefix(t *testing.T) {
	pc := &shakePrecompile{}
	out32, _ := pc.Run(makeShakeInput(256, 32, []byte("test")))
	out1024, _ := pc.Run(makeShakeInput(256, 1024, []byte("test")))
	if len(out1024) != 1024 {
		t.Fatalf("expected 1024 bytes, got %d", len(out1024))
	}
	if hex.EncodeToString(out32) != hex.EncodeToString(out1024[:32]) {
		t.Error("XOF prefix mismatch")
	}
}

func TestShake256CrossCheckGeth(t *testing.T) {
	data := []byte("Falcon-512 NTT post-quantum test vector")
	h := sha3.NewShake256()
	h.Write(data)
	expected := make([]byte, 64)
	h.Read(expected)

	pc := &shakePrecompile{}
	got, err := pc.Run(makeShakeInput(256, 64, data))
	if err != nil {
		t.Fatal(err)
	}
	if hex.EncodeToString(got) != hex.EncodeToString(expected) {
		t.Errorf("cross-check failed\n  geth:  %s\n  precomp: %s",
			hex.EncodeToString(expected), hex.EncodeToString(got))
	}
}

func TestShakeGas(t *testing.T) {
	pc := &shakePrecompile{}
	input := makeShakeInput(256, 32, make([]byte, 64))
	gas := pc.RequiredGas(input)
	// 60 + (2+1)*12 = 96
	if gas != 96 {
		t.Errorf("expected gas=96, got %d", gas)
	}
}

func TestShakeInvalidMode(t *testing.T) {
	pc := &shakePrecompile{}
	_, err := pc.Run(makeShakeInput(512, 32, nil))
	if err == nil {
		t.Error("expected error for mode=512")
	}
}

// ═══════════════════════════════════════════════════════════════════
//  3-way Benchmarks: x/crypto/sha3 vs pure Go Keccak vs Precompile
// ═══════════════════════════════════════════════════════════════════

func benchXCryptoShakeDirect(b *testing.B, inLen, outLen int) {
	data := make([]byte, inLen)
	for i := range data { data[i] = byte(i) }
	out := make([]byte, outLen)
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		h := sha3.NewShake256()
		h.Write(data)
		h.Read(out)
	}
}

func benchPureGoKeccak(b *testing.B, inLen, outLen int) {
	data := make([]byte, inLen)
	for i := range data { data[i] = byte(i) }
	out := make([]byte, outLen)
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		shakeGo(data, out, 256)
	}
}

func benchPrecompileRun(b *testing.B, inLen, outLen int) {
	pc := &shakePrecompile{}
	input := makeShakeInput(256, outLen, make([]byte, inLen))
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		pc.Run(input)
	}
}

// ── 64B in, 32B out ──
func BenchmarkShakeCompare_256_64_32_XCryptoDirect(b *testing.B)  { benchXCryptoShakeDirect(b, 64, 32) }
func BenchmarkShakeCompare_256_64_32_PureGoKeccak(b *testing.B)   { benchPureGoKeccak(b, 64, 32) }
func BenchmarkShakeCompare_256_64_32_PrecompileRun(b *testing.B)  { benchPrecompileRun(b, 64, 32) }

// ── 256B in, 32B out ──
func BenchmarkShakeCompare_256_256_32_XCryptoDirect(b *testing.B) { benchXCryptoShakeDirect(b, 256, 32) }
func BenchmarkShakeCompare_256_256_32_PureGoKeccak(b *testing.B)  { benchPureGoKeccak(b, 256, 32) }
func BenchmarkShakeCompare_256_256_32_PrecompileRun(b *testing.B) { benchPrecompileRun(b, 256, 32) }

// ── 64B in, 1024B out ──
func BenchmarkShakeCompare_256_64_1024_XCryptoDirect(b *testing.B)  { benchXCryptoShakeDirect(b, 64, 1024) }
func BenchmarkShakeCompare_256_64_1024_PureGoKeccak(b *testing.B)   { benchPureGoKeccak(b, 64, 1024) }
func BenchmarkShakeCompare_256_64_1024_PrecompileRun(b *testing.B)  { benchPrecompileRun(b, 64, 1024) }

// ── Falcon hash-to-point: 40B in, 2048B out ──
func BenchmarkShakeCompare_256_40_2048_XCryptoDirect(b *testing.B) { benchXCryptoShakeDirect(b, 40, 2048) }
func BenchmarkShakeCompare_256_40_2048_PureGoKeccak(b *testing.B)  { benchPureGoKeccak(b, 40, 2048) }
func BenchmarkShakeCompare_256_40_2048_PrecompileRun(b *testing.B) { benchPrecompileRun(b, 40, 2048) }

// ── Falcon SamplerZ: 40B in, 10240B out ──
func BenchmarkShakeCompare_256_40_10240_XCryptoDirect(b *testing.B) { benchXCryptoShakeDirect(b, 40, 10240) }
func BenchmarkShakeCompare_256_40_10240_PureGoKeccak(b *testing.B)  { benchPureGoKeccak(b, 40, 10240) }
func BenchmarkShakeCompare_256_40_10240_PrecompileRun(b *testing.B) { benchPrecompileRun(b, 40, 10240) }
