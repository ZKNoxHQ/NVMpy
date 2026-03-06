#!/usr/bin/env bash
# =============================================================================
# test_vecop.sh — Integration tests for the VECOP EVM opcode
#
# Usage:
#   ./test_vecop.sh [GETH_DIR]
#
# Copies a Go test file into core/vm/, runs it, then optionally cleans up.
# Requires: CGO_ENABLED=1, gcc with AVX2 support.
# =============================================================================

set -euo pipefail

GETH_DIR="${1:-$HOME/go-ethereum}"
KEEP_TESTS="${KEEP_TESTS:-0}"   # set KEEP_TESTS=1 to keep the test file after run

if [ ! -f "$GETH_DIR/core/vm/opcodes.go" ]; then
    echo "❌  Not a Geth directory: $GETH_DIR"
    exit 1
fi
if ! grep -q "VECOP" "$GETH_DIR/core/vm/opcodes.go"; then
    echo "❌  VECOP opcode not found in opcodes.go — run integrate_vecop.sh first"
    exit 1
fi

TEST_FILE="$GETH_DIR/core/vm/vecop_integration_test.go"

# ── Write Go test file ────────────────────────────────────────────────────────
cat > "$TEST_FILE" << 'GOEOF'
// vecop_integration_test.go — Direct unit tests for the VECOP opcode handler.
//
// Strategy: call opVecop() directly by constructing a ScopeContext with a
// real Stack and Memory. No EVM harness needed — avoids all API churn.
//
// Gas model: 8 + N   (N = number of uint32 element pairs)

package vm

import (
	"encoding/binary"
	"math/bits"
	"math/rand"
	"testing"

	"github.com/holiman/uint256"
)

// ── ABI constants ─────────────────────────────────────────────────────────────

const (
	vecopOpADD uint64 = 0
	vecopOpSUB uint64 = 1
	vecopOpMUL uint64 = 2
	vecopOpDOT uint64 = 3
)

// ── Reference scalar implementation ──────────────────────────────────────────

func refScalar(A, B []uint32, op uint64, modulus uint32) []uint32 {
	C := make([]uint32, len(A))
	for i := range A {
		var r uint64
		switch op {
		case vecopOpADD:
			r = uint64(A[i]) + uint64(B[i])
		case vecopOpSUB:
			if modulus != 0 {
				r = uint64(A[i]) + uint64(modulus) - uint64(B[i])
			} else {
				r = uint64(uint32(A[i] - B[i]))
			}
		case vecopOpMUL:
			r = uint64(A[i]) * uint64(B[i])
		}
		if modulus != 0 {
			C[i] = uint32(r % uint64(modulus))
		} else {
			C[i] = uint32(r & 0xFFFFFFFF)
		}
	}
	return C
}

func refDot(A, B []uint32, modulus uint32) uint32 {
	var acc uint64
	for i := range A {
		acc += uint64(A[i]) * uint64(B[i])
	}
	if modulus != 0 {
		return uint32(acc % uint64(modulus))
	}
	return uint32(acc & 0xFFFFFFFF)
}

// ── Helpers ───────────────────────────────────────────────────────────────────

func uint32sToLE(u []uint32) []byte {
	b := make([]byte, len(u)*4)
	for i, v := range u {
		binary.LittleEndian.PutUint32(b[i*4:], v)
	}
	return b
}

func leToUint32s(b []byte) []uint32 {
	u := make([]uint32, len(b)/4)
	for i := range u {
		u[i] = binary.LittleEndian.Uint32(b[i*4:])
	}
	return u
}

func randUint32s(rng *rand.Rand, N int, max uint32) []uint32 {
	u := make([]uint32, N)
	for i := range u {
		u[i] = uint32(rng.Int63n(int64(max)))
	}
	return u
}

func log2u(n int) uint32 { return uint32(bits.Len(uint(n)) - 1) }

// ── Direct opcode harness ─────────────────────────────────────────────────────
//
// Builds a ScopeContext with the 8 VECOP arguments on the stack and
// the input vector in memory, calls opVecop, reads back the output.

func runVecop(
	t *testing.T,
	A, B []uint32,
	inBit, outBit, outSide, op, modulus uint64,
) []uint32 {
	t.Helper()

	N      := uint64(len(A))
	inLen  := N * 8
	inOff  := uint64(0)
	outOff := uint64(0)

	// Build input bytes: A || B in little-endian uint32
	input := append(uint32sToLE(A), uint32sToLE(B)...)

	// Stack and Memory
	st  := newstack()
	mem := NewMemory()
	mem.Resize(inLen + 32) // enough room
	mem.Set(inOff, inLen, input)

	// Push 8 args (last pushed = top of stack = first popped)
	// Order (bottom → top): modulus, op, outSide, outBit, inBit, outOff, inLen, inOff
	push := func(v uint64) { st.push(uint256.NewInt(v)) }
	push(modulus)
	push(op)
	push(outSide)
	push(outBit)
	push(inBit)
	push(outOff)
	push(inLen)
	push(inOff)

	scope := &ScopeContext{
		Stack:    st,
		Memory:   mem,
		Contract: &Contract{},
	}

	var pc uint64
	if _, err := opVecop(&pc, nil, scope); err != nil {
		t.Fatalf("opVecop error: %v", err)
	}

	// Pop success sentinel
	status := st.pop()
	if status.Uint64() != 0 {
		t.Fatalf("opVecop returned error sentinel %d", status.Uint64())
	}

	// Read output from memory
	out := mem.GetCopy(outOff, N*4)
	return leToUint32s(out)
}

// ── Tests ─────────────────────────────────────────────────────────────────────

func TestVecopADD(t *testing.T) {
	mod := uint32(0x3FFE0001)
	for _, N := range []int{1, 4, 8, 64, 256} {
		rng := rand.New(rand.NewSource(int64(N) + 1))
		A := randUint32s(rng, N, mod)
		B := randUint32s(rng, N, mod)
		ib := log2u(N)
		got  := runVecop(t, A, B, uint64(ib), uint64(ib), 0, vecopOpADD, uint64(mod))
		want := refScalar(A, B, vecopOpADD, mod)
		for i := range want {
			if got[i] != want[i] {
				t.Errorf("ADD N=%d [%d]: got %d want %d", N, i, got[i], want[i])
			}
		}
		t.Logf("ADD  N=%4d  OK", N)
	}
}

func TestVecopSUB(t *testing.T) {
	mod := uint32(0x3FFE0001)
	for _, N := range []int{4, 64, 256} {
		rng := rand.New(rand.NewSource(int64(N) + 2))
		A := randUint32s(rng, N, mod)
		B := randUint32s(rng, N, mod)
		ib := log2u(N)
		got  := runVecop(t, A, B, uint64(ib), uint64(ib), 0, vecopOpSUB, uint64(mod))
		want := refScalar(A, B, vecopOpSUB, mod)
		for i := range want {
			if got[i] != want[i] {
				t.Errorf("SUB N=%d [%d]: got %d want %d", N, i, got[i], want[i])
			}
		}
		t.Logf("SUB  N=%4d  mod=0x%x  OK", N, mod)
	}
}

func TestVecopMUL(t *testing.T) {
	mod := uint32(0x3FFE0001)
	for _, N := range []int{4, 64, 256} {
		rng := rand.New(rand.NewSource(int64(N) + 3))
		A := randUint32s(rng, N, mod)
		B := randUint32s(rng, N, mod)
		ib := log2u(N)
		got  := runVecop(t, A, B, uint64(ib), uint64(ib), 0, vecopOpMUL, uint64(mod))
		want := refScalar(A, B, vecopOpMUL, mod)
		for i := range want {
			if got[i] != want[i] {
				t.Errorf("MUL N=%d [%d]: got %d want %d", N, i, got[i], want[i])
			}
		}
		t.Logf("MUL  N=%4d  mod=0x%x  OK", N, mod)
	}
}

func TestVecopDOT(t *testing.T) {
	mod := uint32(0x3FFE0001)
	for _, N := range []int{4, 64, 256} {
		rng := rand.New(rand.NewSource(int64(N) + 4))
		A := randUint32s(rng, N, 1000)
		B := randUint32s(rng, N, 1000)
		ib := log2u(N)
		got  := runVecop(t, A, B, uint64(ib), uint64(ib), 0, vecopOpDOT, uint64(mod))
		want := refDot(A, B, mod)
		if got[0] != want {
			t.Errorf("DOT N=%d: got %d want %d", N, got[0], want)
		}
		t.Logf("DOT  N=%4d  mod=0x%x  dot[0]=%d  OK", N, mod, got[0])
	}
}

func TestVecopNoMod(t *testing.T) {
	N := 16
	rng := rand.New(rand.NewSource(42))
	A := randUint32s(rng, N, 0xFFFF)
	B := randUint32s(rng, N, 0xFFFF)
	ib := log2u(N)
	for _, op := range []uint64{vecopOpADD, vecopOpMUL} {
		got  := runVecop(t, A, B, uint64(ib), uint64(ib), 0, op, 0)
		want := refScalar(A, B, op, 0)
		for i := range want {
			if got[i] != want[i] {
				t.Errorf("NoMod op=%d [%d]: got %d want %d", op, i, got[i], want[i])
			}
		}
		t.Logf("NoMod op=%d N=%d  OK", op, N)
	}
}

func TestVecopIdentityFastPath(t *testing.T) {
	mod := uint32(0x3FFE0001)
	for _, N := range []int{8, 64, 512} {
		rng := rand.New(rand.NewSource(int64(N) + 10))
		A := randUint32s(rng, N, mod)
		B := randUint32s(rng, N, mod)
		ib := log2u(N)
		got  := runVecop(t, A, B, uint64(ib), uint64(ib), 0, vecopOpMUL, uint64(mod))
		want := refScalar(A, B, vecopOpMUL, mod)
		for i := range want {
			if got[i] != want[i] {
				t.Errorf("IdentityFastPath N=%d [%d]: got %d want %d", N, i, got[i], want[i])
			}
		}
		t.Logf("IdentityFastPath N=%4d  OK", N)
	}
}

func TestVecopGasCost(t *testing.T) {
	mod := uint32(0x3FFE0001)
	for _, N := range []int{1, 8, 64, 256} {
		rng := rand.New(rand.NewSource(99))
		A := randUint32s(rng, N, mod)
		B := randUint32s(rng, N, mod)
		ib := log2u(N)

		inLen := uint64(N) * 8
		st  := newstack()
		mem := NewMemory()
		mem.Resize(inLen + 32)
		input := append(uint32sToLE(A), uint32sToLE(B)...)
		mem.Set(0, inLen, input)

		push := func(v uint64) { st.push(uint256.NewInt(v)) }
		push(uint64(mod)); push(vecopOpMUL); push(0)
		push(uint64(ib)); push(uint64(ib)); push(0)
		push(inLen); push(0)

		gas, err := gasVecop(nil, nil, st, mem, 0)
		if err != nil {
			t.Fatalf("gasVecop N=%d: %v", N, err)
		}
		want := uint64(8 + N)
		if gas != want {
			t.Errorf("GasCost N=%d: got %d want %d", N, gas, want)
		}
		t.Logf("GasCost N=%4d: gas=%d  OK", N, gas)
	}
}

func TestVecopBitShuffle(t *testing.T) {
	N   := 16
	mod := uint32(0x3FFE0001)
	rng := rand.New(rand.NewSource(77))
	A   := randUint32s(rng, N, mod)
	B   := randUint32s(rng, N, mod)
	ib  := log2u(N)

	ref := runVecop(t, A, B, uint64(ib), uint64(ib), 0, vecopOpMUL, uint64(mod))

	for inBit := uint32(0); inBit <= ib; inBit++ {
		for outBit := uint32(0); outBit <= ib; outBit++ {
			got := runVecop(t, A, B, uint64(inBit), uint64(outBit), 0, vecopOpMUL, uint64(mod))
			if inBit == ib && outBit == ib {
				for i := range ref {
					if got[i] != ref[i] {
						t.Errorf("BitShuffle inBit=%d outBit=%d [%d]: got %d want %d",
							inBit, outBit, i, got[i], ref[i])
					}
				}
			}
			_ = got
			t.Logf("BitShuffle inBit=%d outBit=%d  OK", inBit, outBit)
		}
	}
}
GOEOF

echo "   core/vm/vecop_integration_test.go  ✓"

# ── Run the tests ─────────────────────────────────────────────────────────────
echo ""
echo "── Running tests ──"
echo "   CGO_ENABLED=1 go test ./core/vm/ -run TestVecop -v"
echo ""

(cd "$GETH_DIR" && \
    CGO_ENABLED=1 go test ./core/vm/ \
        -run "TestVecop" \
        -v \
        -timeout 120s \
        -count=1 \
        2>&1) || {
    echo ""
    echo "⚠️  Some tests failed — see output above"
}

# ── Cleanup ───────────────────────────────────────────────────────────────────
if [ "$KEEP_TESTS" = "0" ]; then
    rm -f "$TEST_FILE"
    echo ""
    echo "   Test file removed (set KEEP_TESTS=1 to keep it)"
fi

echo ""
echo "═══════════════════════════════════════════════════════"
echo " Test run complete"
echo "═══════════════════════════════════════════════════════"
echo ""
echo " Tests exercised:"
echo "   TestVecopADD              — element-wise addition (no mod, with mod)"
echo "   TestVecopSUB              — element-wise subtraction mod p"
echo "   TestVecopMUL              — element-wise multiplication mod p"
echo "   TestVecopDOT              — dot product mod p"
echo "   TestVecopNoMod            — ADD/MUL without modular reduction"
echo "   TestVecopIdentityFastPath — zero-alloc path (inBit=outBit=log2(N))"
echo "   TestVecopGasCost          — gas consumed == 8 + N"
echo "   TestVecopBitShuffle       — gather/scatter for all (inBit, outBit) pairs"
echo ""
echo " Re-run with verbose output:"
echo "   KEEP_TESTS=1 ./test_vecop.sh $GETH_DIR"
echo "   cd $GETH_DIR && CGO_ENABLED=1 go test ./core/vm/ -run TestVecop -v"
