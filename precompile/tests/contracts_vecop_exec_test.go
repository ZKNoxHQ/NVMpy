package vm

import (
	"bytes"
	"encoding/binary"
	"math/rand"
	"testing"
)

// Single-pass execution (vecOpExecBE of the build, and vecOpExecBEGo on
// every build) against the reference: parse, decode, vecOpKernelGo, encode.

func vecOpRefRun(input []byte) ([]byte, error) {
	op, mod, inBit, in, N, mask, err := vecOpParseInput(input)
	if err != nil {
		return nil, err
	}
	if op == vecOpWhere {
		return vecOpEncodeBE(vecOpKernelWhere(in, N, inBit, mask)), nil
	}
	return vecOpEncodeBE(vecOpKernelGo(in, N, inBit, op, mod)), nil
}

// randomVecOpInput: valid input, every op, adversarial moduli, unreduced lanes.
func randomVecOpInput(rng *rand.Rand, maxLogN int) []byte {
	flags := []byte{'+', '-', '*', '.', 'P', 'W', 'R', 'H', 'T'}
	mods := []uint64{0, 1, 2, 3, 12289, 8380417, 998244353, 2147483647, 1<<32 - 5, 1<<32 - 1}
	logN := rng.Intn(maxLogN + 1)
	N := 1 << logN
	flag := flags[rng.Intn(len(flags))]
	var param uint64
	switch flag {
	case 'P', 'W':
	case 'R', 'H':
		param = uint64(rng.Intn(N + 3))
	case 'T':
		param = uint64(rng.Intn(6)) | uint64(1<<rng.Intn(logN+1))<<16
	default:
		param = mods[rng.Intn(len(mods))]
		if rng.Intn(4) == 0 {
			param = uint64(rng.Uint32())
		}
	}
	in := specInput(flag, be32(param), be32(uint64(rng.Intn(logN+1))), 2*N)
	if flag == 'W' {
		rng.Read(in[32:64])
	}
	reduced := rng.Intn(3) == 0 && param > 1
	for i := 0; i < 2*N; i++ {
		v := rng.Uint32()
		switch {
		case flag == 'P' && rng.Intn(3) != 0:
			v %= uint32(N + 2)
		case reduced:
			v %= uint32(param)
		case rng.Intn(8) == 0:
			v = 1<<32 - 1 - uint32(rng.Intn(3))
		}
		binary.BigEndian.PutUint32(in[vecOpHeaderLen+4*i:], v)
	}
	return in
}

func TestVecOpExecMatchesReference(t *testing.T) {
	rng := rand.New(rand.NewSource(77))
	p := &vecOpPrecompile{}
	for it := 0; it < 30000; it++ {
		input := randomVecOpInput(rng, 10)
		want, err := vecOpRefRun(input)
		if err != nil {
			t.Fatalf("reference rejected a valid input: %v", err)
		}
		got, err := p.Run(input)
		if err != nil || !bytes.Equal(got, want) {
			t.Fatalf("Run: op=%c N=%d: err=%v", input[31], (len(input)-96)/8, err)
		}
		op, mod, inBit, N, logN, mask, _ := vecOpParseHeader(input)
		out := make([]byte, 4*N)
		rng.Read(out) // every byte must be overwritten
		vecOpExecBEGo(input[vecOpHeaderLen:], out, N, logN, inBit, op, mod, mask)
		if !bytes.Equal(out, want) {
			t.Fatalf("vecOpExecBEGo: op=%c N=%d inBit=%d mod=%d", input[31], N, inBit, mod)
		}
	}
}

func TestVecOpExecLargeN(t *testing.T) {
	rng := rand.New(rand.NewSource(78))
	p := &vecOpPrecompile{}
	for it := 0; it < 60; it++ {
		logN := 11 + rng.Intn(6) // 2^11 .. 2^16
		N := 1 << logN
		flag := []byte{'+', '-', '*', '.', 'T'}[rng.Intn(5)]
		param := uint64(12289)
		if flag == 'T' {
			param = 2 | 1<<16
		}
		input := specInput(flag, be32(param), be32(uint64(rng.Intn(logN+1))), 2*N)
		rng.Read(input[vecOpHeaderLen:])
		want, _ := vecOpRefRun(input)
		if got, err := p.Run(input); err != nil || !bytes.Equal(got, want) {
			t.Fatalf("op=%c N=%d: err=%v", flag, N, err)
		}
	}
}
