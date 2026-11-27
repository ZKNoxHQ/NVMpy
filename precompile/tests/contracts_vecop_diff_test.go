//go:build vecop_avx2

package vm

import (
	"bytes"
	"math/rand"
	"testing"
)

// Differential tests: C/AVX2 kernel against the pure Go reference on every
// op except WHERE (computed in Go on both builds), random valid shapes,
// adversarial moduli and unreduced lanes.

func diffRunGo(input []byte) ([]byte, error) {
	op, mod, inBit, in, N, mask, err := vecOpParseInput(input)
	if err != nil {
		return nil, err
	}
	if op == vecOpWhere {
		return vecOpEncodeBE(vecOpKernelWhere(in, N, inBit, mask)), nil
	}
	return vecOpEncodeBE(vecOpKernelGo(in, N, inBit, op, mod)), nil
}

func TestVecOpCKernelMatchesGo(t *testing.T) {
	rng := rand.New(rand.NewSource(2026))
	flags := []byte{'+', '-', '*', '.', 'P', 'R', 'H', 'T'}
	mods := []uint64{0, 1, 2, 3, 12289, 8380417, 998244353, 2147483647, 1<<32 - 5, 1<<32 - 1}
	p := &vecOpPrecompile{}
	cases := 0
	for iter := 0; iter < 20000; iter++ {
		logN := rng.Intn(11)
		N := 1 << logN
		flag := flags[rng.Intn(len(flags))]
		var param uint64
		switch flag {
		case 'P':
			param = 0
		case 'R', 'H':
			param = uint64(rng.Intn(N + 3))
		case 'T':
			param = uint64(rng.Intn(6)) | uint64(1<<rng.Intn(logN+1))<<16
		default:
			if rng.Intn(4) == 0 {
				param = uint64(rng.Uint32())
			} else {
				param = mods[rng.Intn(len(mods))]
			}
		}
		inBit := uint64(rng.Intn(logN + 1))
		input := specInput(flag, be32(param), be32(inBit), 2*N)
		reduced := rng.Intn(2) == 0 && param > 1 && flag != 'P'
		for i := 0; i < 2*N; i++ {
			v := rng.Uint32()
			switch {
			case flag == 'P' && i < N && rng.Intn(4) != 0:
				v %= uint32(N + 2)
			case reduced:
				v %= uint32(param)
			case rng.Intn(8) == 0:
				v = 1<<32 - 1 - uint32(rng.Intn(3))
			}
			input[vecOpHeaderLen+4*i] = byte(v >> 24)
			input[vecOpHeaderLen+4*i+1] = byte(v >> 16)
			input[vecOpHeaderLen+4*i+2] = byte(v >> 8)
			input[vecOpHeaderLen+4*i+3] = byte(v)
		}
		want, err := diffRunGo(input)
		if err != nil {
			t.Fatalf("reference rejected a valid input: %v", err)
		}
		got, err := p.Run(input)
		if err != nil {
			t.Fatalf("C path rejected a valid input: %v", err)
		}
		if !bytes.Equal(got, want) {
			t.Fatalf("mismatch: op=%c N=%d inBit=%d param=%d", flag, N, inBit, param)
		}
		cases++
	}
	t.Logf("%d random cases identical", cases)
}

func TestVecOpCKernelRejectsBadShapes(t *testing.T) {
	in := make([]uint32, 2*600)
	if _, err := vecOpCKernelSimple(in, 600, 8, vecOpAdd, 12289); err == nil {
		t.Fatal("N=600 accepted by the C kernel")
	}
	in = make([]uint32, 2*512)
	if _, err := vecOpCKernelSimple(in, 512, 10, vecOpAdd, 12289); err == nil {
		t.Fatal("inBit=10 accepted for N=512")
	}
	if _, err := vecOpCKernelSimple(in, 512, 9, vecOpWhere, 0); err == nil {
		t.Fatal("WHERE accepted by the C kernel")
	}
}
