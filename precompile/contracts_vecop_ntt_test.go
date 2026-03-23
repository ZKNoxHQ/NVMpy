package vm

import (
	"encoding/binary"
	"math/rand"
	"testing"
)

// buildInput builds a precompile input: [opFlag(32) | mod(32) | inBit(32) | outBit(32) | data(4*2N)]
func buildInput(opByte byte, mod uint32, inBit, outBit uint32, data []uint32) []byte {
	header := make([]byte, 128)
	header[31] = opByte
	binary.BigEndian.PutUint32(header[60:64], mod)
	binary.BigEndian.PutUint32(header[92:96], inBit)
	binary.BigEndian.PutUint32(header[124:128], outBit)
	lanes := make([]byte, len(data)*4)
	for i, v := range data {
		binary.BigEndian.PutUint32(lanes[i*4:], v)
	}
	return append(header, lanes...)
}

func decodeOutput(out []byte) []uint32 {
	n := len(out) / 4
	result := make([]uint32, n)
	for i := 0; i < n; i++ {
		result[i] = binary.BigEndian.Uint32(out[i*4:])
	}
	return result
}

func precompileCall(t *testing.T, opByte byte, mod uint32, inBit, outBit uint32, data []uint32) []uint32 {
	t.Helper()
	p := &vecOpPrecompile{}
	input := buildInput(opByte, mod, inBit, outBit, data)
	out, err := p.Run(input)
	if err != nil {
		t.Fatalf("precompile error: %v", err)
	}
	return decodeOutput(out)
}

func modpow64(base, exp, mod uint64) uint64 {
	result := uint64(1)
	base %= mod
	for exp > 0 {
		if exp&1 == 1 {
			result = (result * base) % mod
		}
		exp >>= 1
		base = (base * base) % mod
	}
	return result
}

func bitReverse9(x uint32) uint32 {
	var r uint32
	for i := 0; i < 9; i++ {
		r = (r << 1) | (x & 1)
		x >>= 1
	}
	return r
}

func TestPrecompileNTTRoundtrip(t *testing.T) {
	const Q = uint32(12289)
	const N = 512
	const psi = uint64(10302)
	const invPsi = uint64(8974)
	const nInv = uint32(12265)

	psiRev := make([]uint32, N)
	invPsiRev := make([]uint32, N)
	for i := 0; i < N; i++ {
		br := bitReverse9(uint32(i))
		psiRev[i] = uint32(modpow64(psi, uint64(br), uint64(Q)))
		invPsiRev[i] = uint32(modpow64(invPsi, uint64(br), uint64(Q)))
	}

	for seed := int64(0); seed < 10; seed++ {
		rng := rand.New(rand.NewSource(seed))
		poly := make([]uint32, N)
		for i := range poly {
			poly[i] = uint32(rng.Intn(int(Q)))
		}

		data := make([]uint32, N)
		copy(data, poly)

		// ═══ FORWARD NTT ═══
		for layer := 0; layer < 9; layer++ {
			s := uint32(8 - layer)
			m := 1 << layer
			block := uint32(1) << s

			// REPEAT: build twiddles
			compact := make([]uint32, 2*m)
			for i := 0; i < m; i++ {
				compact[2*i] = 1
				compact[2*i+1] = psiRev[m+i]
			}
			repIn := make([]uint32, 2*N)
			copy(repIn, compact)
			twiddles := precompileCall(t, 'R', uint32(2*m), 9, 9, repIn)

			// MUL: [data | twiddles]
			mulIn := make([]uint32, 2*N)
			copy(mulIn[:N], data)
			copy(mulIn[N:], twiddles)
			products := precompileCall(t, '*', Q, 9, 9, mulIn)

			// ADD/SUB on products, gather by bit s
			sums := precompileCall(t, '+', Q, s, s, products)
			diffs := precompileCall(t, '-', Q, s, s, products)

			// STACK: merge [sums|diffs] → data
			stackIn := make([]uint32, 2*N)
			copy(stackIn[:N/2], sums)
			copy(stackIn[N/2:N], diffs)
			data = precompileCall(t, 'T', 2 | (block << 16), 9, 9, stackIn)
		}

		// ═══ INVERSE NTT ═══
		for s := uint32(0); s < 9; s++ {
			m := 1 << (8 - s)
			block := uint32(1) << s

			// ADD/SUB on data, gather by bit s
			sums := precompileCall(t, '+', Q, s, s, data)
			diffs := precompileCall(t, '-', Q, s, s, data)

			// STACK: merge [sums|diffs] → merged
			stackIn := make([]uint32, 2*N)
			copy(stackIn[:N/2], sums)
			copy(stackIn[N/2:N], diffs)
			merged := precompileCall(t, 'T', 2 | (block << 16), 9, 9, stackIn)

			// Build inverse twiddles
			compact := make([]uint32, 2*m)
			for i := 0; i < m; i++ {
				compact[2*i] = 1
				compact[2*i+1] = invPsiRev[m+i]
			}
			repIn := make([]uint32, 2*N)
			copy(repIn, compact)
			invTw := precompileCall(t, 'R', uint32(2*m), 9, 9, repIn)

			// MUL: [merged | invTwiddles]
			mulIn := make([]uint32, 2*N)
			copy(mulIn[:N], merged)
			copy(mulIn[N:], invTw)
			data = precompileCall(t, '*', Q, 9, 9, mulIn)
		}

		// Scale by N^-1
		for i := range data {
			data[i] = uint32((uint64(data[i]) * uint64(nInv)) % uint64(Q))
		}

		// Verify
		for i := 0; i < N; i++ {
			if data[i] != poly[i] {
				t.Fatalf("Seed %d: mismatch at [%d]: expected %d, got %d", seed, i, poly[i], data[i])
			}
		}
	}
	t.Logf("NTT roundtrip via STACK: 10 random seeds PASS")
}

func TestStackBasic(t *testing.T) {
	// s=0, block=1: element interleave
	// [S0,S1,S2,S3, D0,D1,D2,D3] → [S0,D0,S1,D1,S2,D2,S3,D3]
	in := make([]uint32, 16) // 2N=16, N=8
	in[0], in[1], in[2], in[3] = 10, 20, 30, 40    // sums
	in[4], in[5], in[6], in[7] = 100, 200, 300, 400 // diffs
	r := precompileCall(t, 'T', 2 | (1 << 16), 3, 3, in)
	expect := []uint32{10, 100, 20, 200, 30, 300, 40, 400}
	for i, v := range expect {
		if r[i] != v {
			t.Fatalf("block=1: [%d] expected %d, got %d", i, v, r[i])
		}
	}

	// s=1, block=2: pair interleave
	// [S0,S1,S2,S3, D0,D1,D2,D3] → [S0,S1,D0,D1,S2,S3,D2,D3]
	r = precompileCall(t, 'T', 2 | (2 << 16), 3, 3, in)
	expect = []uint32{10, 20, 100, 200, 30, 40, 300, 400}
	for i, v := range expect {
		if r[i] != v {
			t.Fatalf("block=2: [%d] expected %d, got %d", i, v, r[i])
		}
	}

	// s=2, block=4: identity (N=8, half=4, one group)
	r = precompileCall(t, 'T', 2 | (4 << 16), 3, 3, in)
	expect = []uint32{10, 20, 30, 40, 100, 200, 300, 400}
	for i, v := range expect {
		if r[i] != v {
			t.Fatalf("block=4: [%d] expected %d, got %d", i, v, r[i])
		}
	}

	t.Log("STACK basic tests: PASS")
}

func TestPrecompileBasicOps(t *testing.T) {
	// ADD
	r := precompileCall(t, '+', 100, 2, 2, []uint32{1, 2, 3, 4, 10, 20, 30, 40})
	if len(r) != 4 {
		t.Fatalf("ADD: expected 4 outputs, got %d", len(r))
	}
	if r[0] != 11 || r[1] != 22 || r[2] != 33 || r[3] != 44 {
		t.Fatalf("ADD: expected [11,22,33,44], got %v", r)
	}

	// SUB
	r = precompileCall(t, '-', 12289, 2, 2, []uint32{1, 2, 3, 4, 10, 20, 30, 40})
	if r[0] != 12280 {
		t.Fatalf("SUB: expected 12280, got %d", r[0])
	}

	// MUL
	r = precompileCall(t, '*', 12289, 2, 2, []uint32{100, 200, 300, 400, 50, 60, 70, 80})
	if r[2] != 8711 {
		t.Fatalf("MUL: expected 8711, got %d", r[2])
	}

	// REPEAT
	r = precompileCall(t, 'R', 2, 3, 3, []uint32{42, 99, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0})
	if r[0] != 42 || r[3] != 42 || r[4] != 99 || r[7] != 99 {
		t.Fatalf("REPEAT: expected [42,42,42,42,99,99,99,99], got %v", r)
	}

	t.Log("Basic ops with N output: PASS")
}
