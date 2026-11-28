package vm

import (
	"encoding/binary"
	"math/big"
	"math/rand"
	"testing"
)

// Input validation and exact arithmetic (both builds).

func specInput(flag byte, param []byte, inBit []byte, lanes int) []byte {
	in := make([]byte, vecOpHeaderLen+4*lanes)
	in[31] = flag
	copy(in[64-len(param):64], param)
	copy(in[96-len(inBit):96], inBit)
	return in
}

func be32(v uint64) []byte {
	b := make([]byte, 8)
	binary.BigEndian.PutUint64(b, v)
	return b
}

func TestVecOpRejectsInvalidShapes(t *testing.T) {
	p := &vecOpPrecompile{}
	cases := []struct {
		name string
		in   []byte
	}{
		{"short header", make([]byte, 95)},
		{"no lanes", specInput('+', be32(7), be32(0), 0)},
		{"odd lane count", specInput('+', be32(7), be32(0), 3)},
		{"N=3 (not 2^k)", specInput('+', be32(7), be32(0), 6)},
		{"N=600 (fast_gather overflow before the fix)", specInput('+', be32(12289), be32(8), 1200)},
		{"N=500", specInput('+', be32(12289), be32(3), 1000)},
		{"N=2^17", specInput('+', be32(7), be32(0), 2<<17)},
		{"inBit > log2 N", specInput('+', be32(7), be32(5), 32)},
		{"inBit = 2^32 (was truncated to 0)", specInput('+', be32(7), be32(1<<32), 32)},
		{"inBit = 2^255", specInput('+', be32(7), append([]byte{0x80}, make([]byte, 31)...), 32)},
		{"modulus >= 2^32", specInput('*', be32(1<<32), be32(0), 32)},
		{"PERMUTE with modulus", specInput('P', be32(3), be32(0), 32)},
		{"unknown op", specInput('x', be32(7), be32(0), 32)},
	}
	nonzero := specInput('+', be32(7), be32(0), 32)
	nonzero[0] = 1
	cases = append(cases, struct {
		name string
		in   []byte
	}{"op flag with a non-zero prefix", nonzero})

	for _, c := range cases {
		if _, err := p.Run(c.in); err == nil {
			t.Errorf("%s: accepted", c.name)
		}
		if g := p.RequiredGas(c.in); g == 0 {
			t.Errorf("%s: RequiredGas = 0", c.name)
		}
	}
}

func TestVecOpAcceptsEveryValidInBit(t *testing.T) {
	p := &vecOpPrecompile{}
	for logN := 0; logN <= 10; logN++ {
		N := 1 << logN
		for ib := 0; ib <= logN; ib++ {
			if _, err := p.Run(specInput('+', be32(12289), be32(uint64(ib)), 2*N)); err != nil {
				t.Fatalf("N=%d inBit=%d: %v", N, ib, err)
			}
		}
	}
}

// Reference: exact residues on big integers.
func refArith(op int, a, b, m uint32) uint32 {
	A, B := new(big.Int).SetUint64(uint64(a)), new(big.Int).SetUint64(uint64(b))
	r := new(big.Int)
	switch op {
	case vecOpAdd:
		r.Add(A, B)
	case vecOpSub:
		r.Sub(A, B)
	case vecOpMul:
		r.Mul(A, B)
	}
	if m == 0 {
		r.Mod(r, new(big.Int).Lsh(big.NewInt(1), 32))
	} else {
		r.Mod(r, new(big.Int).SetUint64(uint64(m))) // Euclidean: in [0, m)
	}
	return uint32(r.Uint64())
}

func TestVecOpArithmeticExactOnUnreducedInputs(t *testing.T) {
	rng := rand.New(rand.NewSource(7))
	mods := []uint32{0, 1, 2, 3, 12289, 8380417, 2147483647, 1<<32 - 5, 1<<32 - 1}
	for _, m := range mods {
		for _, op := range []int{vecOpAdd, vecOpSub, vecOpMul} {
			N := 64
			in := make([]uint32, 2*N)
			for i := range in {
				switch rng.Intn(3) {
				case 0:
					in[i] = rng.Uint32()
				case 1:
					in[i] = 1<<32 - 1 - uint32(rng.Intn(4))
				default:
					in[i] = uint32(rng.Intn(4))
				}
			}
			C := vecOpKernelGo(in, N, 6, op, m)
			for j := 0; j < N; j++ {
				if want := refArith(op, in[j], in[N+j], m); C[j] != want {
					t.Fatalf("op=%d m=%d a=%d b=%d: got %d want %d", op, m, in[j], in[N+j], C[j], want)
				}
			}
		}
	}
}

func TestVecOpDotExact(t *testing.T) {
	rng := rand.New(rand.NewSource(9))
	for _, m := range []uint32{0, 1, 12289, 1<<32 - 5} {
		N := 256
		in := make([]uint32, 2*N)
		for i := range in {
			in[i] = rng.Uint32()
		}
		sum := new(big.Int)
		for j := 0; j < N; j++ {
			sum.Add(sum, new(big.Int).Mul(big.NewInt(int64(in[j])), big.NewInt(int64(in[N+j]))))
		}
		mod := new(big.Int).Lsh(big.NewInt(1), 32)
		if m != 0 {
			mod.SetUint64(uint64(m))
		}
		want := uint32(new(big.Int).Mod(sum, mod).Uint64())
		C := vecOpKernelGo(in, N, 8, vecOpDot, m)
		if C[0] != want {
			t.Fatalf("DOT m=%d: got %d want %d", m, C[0], want)
		}
		for j := 1; j < N; j++ {
			if C[j] != 0 {
				t.Fatalf("DOT m=%d: C[%d] = %d", m, j, C[j])
			}
		}
	}
}

func TestVecOpPermuteAndDotThroughRun(t *testing.T) {
	// The AVX2 kernel used to compute MUL for both; Run must give the
	// reference values on either build.
	p := &vecOpPrecompile{}
	N := 16
	lanes := make([]uint32, 2*N)
	for j := 0; j < N; j++ {
		lanes[j] = uint32((5*j + 3) % (N + 2)) // indices, some out of range
		lanes[N+j] = uint32(100 + j)
	}
	in := specInput('P', nil, be32(4), 2*N)
	for i, v := range lanes {
		binary.BigEndian.PutUint32(in[vecOpHeaderLen+4*i:], v)
	}
	out, err := p.Run(in)
	if err != nil {
		t.Fatal(err)
	}
	for j := 0; j < N; j++ {
		want := uint32(0)
		if int(lanes[j]) < N {
			want = lanes[N+int(lanes[j])]
		}
		if got := binary.BigEndian.Uint32(out[4*j:]); got != want {
			t.Fatalf("PERMUTE C[%d] = %d, want %d", j, got, want)
		}
	}
	in[31] = '.'
	copy(in[32:64], specInput(0, be32(12289), nil, 0)[32:64])
	out, err = p.Run(in)
	if err != nil {
		t.Fatal(err)
	}
	var acc uint64
	for j := 0; j < N; j++ {
		acc = (acc + uint64(lanes[j])*uint64(lanes[N+j])) % 12289
	}
	if got := binary.BigEndian.Uint32(out); got != uint32(acc) {
		t.Fatalf("DOT = %d, want %d", got, acc)
	}
}

func TestVecOpGasTableShape(t *testing.T) {
	for op := 0; op <= 8; op++ {
		prev := uint64(0)
		for logN := 0; logN <= 16; logN++ {
			g := VecopLookupGas(op, 1<<logN)
			if g == 0 || g < prev {
				t.Fatalf("op=%d N=%d: gas %d after %d", op, 1<<logN, g, prev)
			}
			prev = g
		}
		// any other N (opcode path): next power of two up to 1024, then next multiple of 1024
		for _, c := range [][2]int{{3, 4}, {600, 1024}, {1025, 2048}, {1500, 2048}, {5000, 5120}} {
			if got, want := VecopLookupGas(op, c[0]), VecopLookupGas(op, c[1]); got != want {
				t.Fatalf("op=%d N=%d: gas %d, want %d (as N=%d)", op, c[0], got, want, c[1])
			}
		}
	}
}
