package vm

import (
	"bytes"
	"math/rand"
	"testing"

	"github.com/holiman/uint256"
)

// VECOP opcode against the precompile reference (vecOpRefRun, from
// contracts_vecop_exec_test.go): in place, overlapping ranges, invalid
// operands, memory gas. Runs in geth core/vm next to the precompile files.

var opcodeFlags = map[byte]uint64{'+': 0, '-': 1, '*': 2, '.': 3, 'P': 4, 'W': 5, 'R': 6, 'H': 7, 'T': 8}

type vecopCall struct {
	inOff, inLen, outOff, inBit, op, mod *uint256.Int
}

func runOpVecop(mem *Memory, c vecopCall) uint64 {
	st := newstack()
	for _, v := range []*uint256.Int{c.mod, c.op, c.inBit, c.outOff, c.inLen, c.inOff} {
		st.push(v)
	}
	size, overflow := memoryVecop(st)
	if overflow {
		panic("memory overflow")
	}
	if size > uint64(mem.Len()) {
		mem.Resize((size + 31) / 32 * 32)
	}
	scope := &ScopeContext{Memory: mem, Stack: st}
	var pc uint64
	if _, err := opVecop(&pc, nil, scope); err != nil {
		panic(err)
	}
	r := st.pop()
	return r.Uint64()
}

// callFromInput: lay out a precompile input as opcode operands.
func callFromInput(input []byte, inOff, outOff uint64) (vecopCall, []byte) {
	lanes := input[vecOpHeaderLen:]
	mod := new(uint256.Int).SetBytes(input[32:64])
	return vecopCall{
		inOff:  uint256.NewInt(inOff),
		inLen:  uint256.NewInt(uint64(len(lanes))),
		outOff: uint256.NewInt(outOff),
		inBit:  new(uint256.Int).SetBytes(input[64:96]),
		op:     uint256.NewInt(opcodeFlags[input[31]]),
		mod:    mod,
	}, lanes
}

func TestOpVecopMatchesPrecompile(t *testing.T) {
	rng := rand.New(rand.NewSource(91))
	for it := 0; it < 8000; it++ {
		input := randomVecOpInput(rng, 10)
		want, err := vecOpRefRun(input)
		if err != nil {
			t.Fatal(err)
		}
		inLen := uint64(len(input) - vecOpHeaderLen)
		inOff := uint64(32 * rng.Intn(8))
		var outOff uint64
		switch rng.Intn(4) {
		case 0: // in place on the input
			outOff = inOff
		case 1: // overlapping the end of the input
			outOff = inOff + inLen/2 + 4*uint64(rng.Intn(2))
		default: // disjoint
			outOff = inOff + inLen + uint64(32*rng.Intn(4))
		}
		c, lanes := callFromInput(input, inOff, outOff)
		mem := NewMemory()
		mem.Resize(4096 + 2*inLen)
		rng.Read(mem.Data())
		before := bytes.Clone(mem.Data())
		copy(mem.Data()[inOff:], lanes)
		copy(before[inOff:], lanes)
		if r := runOpVecop(mem, c); r != 0 {
			t.Fatalf("op=%c N=%d: pushed %d", input[31], inLen/8, r)
		}
		got := mem.Data()
		if !bytes.Equal(got[outOff:outOff+inLen/2], want) {
			t.Fatalf("op=%c N=%d inOff=%d outOff=%d: wrong output", input[31], inLen/8, inOff, outOff)
		}
		// nothing else written
		if !bytes.Equal(got[:outOff], before[:outOff]) || !bytes.Equal(got[outOff+inLen/2:], before[outOff+inLen/2:]) {
			t.Fatalf("op=%c: memory outside the output range changed", input[31])
		}
		mem.Free()
	}
}

func TestOpVecopRejects(t *testing.T) {
	big := new(uint256.Int).Lsh(uint256.NewInt(1), 64)
	base := vecopCall{uint256.NewInt(0), uint256.NewInt(8 * 64), uint256.NewInt(1024),
		uint256.NewInt(0), uint256.NewInt(2), uint256.NewInt(12289)}
	cases := map[string]func(c *vecopCall){
		"N=3":             func(c *vecopCall) { c.inLen = uint256.NewInt(24) },
		"N=600":           func(c *vecopCall) { c.inLen = uint256.NewInt(4800); c.inBit = uint256.NewInt(8) },
		"inBit > log2 N":  func(c *vecopCall) { c.inBit = uint256.NewInt(7) },
		"inBit = 2^64":    func(c *vecopCall) { c.inBit = new(uint256.Int).Set(big) },
		"op = 9":          func(c *vecopCall) { c.op = uint256.NewInt(9) },
		"op = 2^64 + 2":   func(c *vecopCall) { c.op = new(uint256.Int).AddUint64(big, 2) },
		"mod = 2^32":      func(c *vecopCall) { c.mod = uint256.NewInt(1 << 32) },
		"PERMUTE mod = 3": func(c *vecopCall) { c.op = uint256.NewInt(4); c.mod = uint256.NewInt(3) },
	}
	for name, edit := range cases {
		c := base
		edit(&c)
		mem := NewMemory()
		mem.Resize(16384)
		for i := range mem.Data() {
			mem.Data()[i] = byte(i)
		}
		before := bytes.Clone(mem.Data())
		if r := runOpVecop(mem, c); r != 1 {
			t.Errorf("%s: pushed %d, want 1", name, r)
		}
		if !bytes.Equal(mem.Data(), before) {
			t.Errorf("%s: memory changed", name)
		}
		mem.Free()
	}
}

func TestOpVecopGasAndMemory(t *testing.T) {
	st := newstack()
	push := func(vals ...uint64) {
		st = newstack()
		for i := len(vals) - 1; i >= 0; i-- {
			st.push(uint256.NewInt(vals[i]))
		}
	}
	// inOffset=0, inLen=4096 (N=512), outOffset=8192, inBit=9, MUL, q
	push(0, 4096, 8192, 9, 2, 12289)
	size, of := memoryVecop(st)
	if of || size != 8192+2048 {
		t.Fatalf("memory size %d overflow %v", size, of)
	}
	mem := NewMemory()
	g, err := gasVecop(nil, nil, st, mem, size)
	words := (size + 31) / 32
	if want := words*3 + words*words/512 + VecopLookupGas(vecOpMul, 512); err != nil || g != want {
		t.Fatalf("gas %d, want %d (memory expansion + table)", g, want)
	}
	// op beyond 2^64 is invalid, not truncated to MUL
	st = newstack()
	for _, v := range []*uint256.Int{uint256.NewInt(12289), new(uint256.Int).AddUint64(new(uint256.Int).Lsh(uint256.NewInt(1), 64), 2),
		uint256.NewInt(9), uint256.NewInt(8192), uint256.NewInt(4096), uint256.NewInt(0)} {
		st.push(v)
	}
	if g, _ := gasVecop(nil, nil, st, NewMemory(), 0); g != vecOpInvalidGas {
		t.Fatalf("op = 2^64+2 charged %d", g)
	}
	// zero length: no expansion; offset beyond 2^64: overflow
	push(1<<40, 0, 1<<40, 0, 0, 0)
	if size, of := memoryVecop(st); of || size != 0 {
		t.Fatalf("inLen = 0: size %d overflow %v", size, of)
	}
	st = newstack()
	for _, v := range []*uint256.Int{uint256.NewInt(0), uint256.NewInt(2), uint256.NewInt(0), uint256.NewInt(0),
		uint256.NewInt(64), new(uint256.Int).Lsh(uint256.NewInt(1), 64)} {
		st.push(v)
	}
	if _, of := memoryVecop(st); !of {
		t.Fatal("inOffset = 2^64 did not overflow")
	}
}
