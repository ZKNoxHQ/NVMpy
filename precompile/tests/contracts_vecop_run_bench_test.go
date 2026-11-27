package vm

import (
	"encoding/binary"
	"fmt"
	"math/rand"
	"testing"
)

// Calibration benchmarks: complete Run (header checks, BE decode, gather,
// kernel, BE encode) on the worst case of each op, N = 2^0 .. 2^10.
// scripts/calibrate.sh turns these timings into vecop_gas_table.go.
//
// Worst case: inBit = 0 (scattered gather, needs N >= 2), unreduced random
// lanes, modulus 2^32 - 5, STACK on its general path (K = 4).

var vecopRunOps = []struct {
	name string
	flag byte
	op   int
}{
	{"ADD", '+', vecOpAdd}, {"SUB", '-', vecOpSub}, {"MUL", '*', vecOpMul},
	{"DOT", '.', vecOpDot}, {"PERMUTE", 'P', vecOpPermute}, {"WHERE", 'W', vecOpWhere},
	{"REPEAT", 'R', vecOpRepeat}, {"RESHAPE", 'H', vecOpReshape}, {"STACK", 'T', vecOpStack},
}

func vecopRunInput(op int, flag byte, N int, rng *rand.Rand) []byte {
	in := make([]byte, vecOpHeaderLen+8*N)
	in[31] = flag
	var param uint64
	switch op {
	case vecOpAdd, vecOpSub, vecOpMul, vecOpDot:
		param = 1<<32 - 5
	case vecOpRepeat:
		param = uint64(N/2 + 1)
	case vecOpReshape:
		param = 2
	case vecOpStack:
		if N >= 4 {
			param = 4 | 1<<16
		} else {
			param = 2 | 1<<16
		}
	}
	if op == vecOpWhere {
		rng.Read(in[32:64])
	} else {
		binary.BigEndian.PutUint64(in[56:64], param)
	}
	// inBit = 0 (worst gather); for N = 1 only inBit = 0 exists anyway
	for i := 0; i < 2*N; i++ {
		v := rng.Uint32()
		if op == vecOpPermute && i%2 == 0 {
			v %= uint32(N + 1) // mostly in range, some out of range
		}
		binary.BigEndian.PutUint32(in[vecOpHeaderLen+4*i:], v)
	}
	return in
}

func BenchmarkVecopRun(b *testing.B) {
	p := &vecOpPrecompile{}
	rng := rand.New(rand.NewSource(1))
	for _, o := range vecopRunOps {
		for logN := 0; logN <= 10; logN++ {
			N := 1 << logN
			input := vecopRunInput(o.op, o.flag, N, rng)
			if _, err := p.Run(input); err != nil {
				b.Fatalf("%s N=%d: %v", o.name, N, err)
			}
			b.Run(fmt.Sprintf("OP=%s/N=%d", o.name, N), func(b *testing.B) {
				b.ReportAllocs()
				for i := 0; i < b.N; i++ {
					_, _ = p.Run(input)
				}
			})
		}
	}
}
