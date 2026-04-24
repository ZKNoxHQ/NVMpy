// contracts_shake.go — SHAKE-256 precompile (address 0x21)
//
// Precompile ABI:
//   Input:  [0..31]  mode   uint256 (256 = SHAKE-256)
//           [32..63] outLen uint256 (desired output bytes, max 65536)
//           [64..]   data   raw input bytes
//   Output: outLen bytes of SHAKE XOF output
//
// Gas: SHAKE_BASE_GAS + (input_words + output_words) * SHAKE_WORD_GAS

package vm

import (
	"errors"
	"math/big"

	"golang.org/x/crypto/sha3"
)

const (
	shakeBaseGas = 60
	shakeWordGas = 12
	shakeMaxOut  = 65536
)

type shakePrecompile struct{}

func (s *shakePrecompile) Name() string {
	return "SHAKE-256"
}

func (s *shakePrecompile) RequiredGas(input []byte) uint64 {
	if len(input) < 64 {
		return shakeBaseGas
	}
	outLen := new(big.Int).SetBytes(input[32:64]).Uint64()
	if outLen > shakeMaxOut {
		outLen = shakeMaxOut
	}
	dataLen := uint64(len(input) - 64)
	inputWords := (dataLen + 31) / 32
	outputWords := (outLen + 31) / 32
	return shakeBaseGas + (inputWords+outputWords)*shakeWordGas
}

func (s *shakePrecompile) Run(input []byte) ([]byte, error) {
	if len(input) < 64 {
		return nil, errors.New("SHAKE: input too short")
	}
	mode := new(big.Int).SetBytes(input[0:32]).Uint64()
	outLen := new(big.Int).SetBytes(input[32:64]).Uint64()
	if mode != 256 {
		return nil, errors.New("SHAKE: mode must be 256")
	}
	if outLen == 0 || outLen > shakeMaxOut {
		return nil, errors.New("SHAKE: outLen out of range")
	}
	data := input[64:]
	output := make([]byte, outLen)

	h := sha3.NewShake256()
	h.Write(data)
	h.Read(output)
	return output, nil
}

// shakeGo — pure Go SHAKE XOF
func shakeGo(input, output []byte, mode int) {
	rate := 168
	if mode == 256 {
		rate = 136
	}
	var state [200]byte

	// Absorb
	off := 0
	for off+rate <= len(input) {
		for i := 0; i < rate; i++ {
			state[i] ^= input[off+i]
		}
		keccakfGoBytes(&state)
		off += rate
	}
	rem := len(input) - off
	for i := 0; i < rem; i++ {
		state[i] ^= input[off+i]
	}
	state[rem] ^= 0x1F
	state[rate-1] ^= 0x80
	keccakfGoBytes(&state)

	// Squeeze
	outOff := 0
	for outOff < len(output) {
		chunk := len(output) - outOff
		if chunk > rate {
			chunk = rate
		}
		copy(output[outOff:outOff+chunk], state[:chunk])
		outOff += chunk
		if outOff < len(output) {
			keccakfGoBytes(&state)
		}
	}
}

// keccakfGoBytes — Keccak-f[1600] on byte array (converts to/from uint64 lanes)
func keccakfGoBytes(b *[200]byte) {
	var st [25]uint64
	for i := 0; i < 25; i++ {
		st[i] = uint64(b[i*8]) | uint64(b[i*8+1])<<8 | uint64(b[i*8+2])<<16 | uint64(b[i*8+3])<<24 |
			uint64(b[i*8+4])<<32 | uint64(b[i*8+5])<<40 | uint64(b[i*8+6])<<48 | uint64(b[i*8+7])<<56
	}
	keccakfGo(&st)
	for i := 0; i < 25; i++ {
		for j := 0; j < 8; j++ {
			b[i*8+j] = byte(st[i] >> (j * 8))
		}
	}
}

// keccakfGo — Keccak-f[1600] permutation in pure Go
func keccakfGo(st *[25]uint64) {
	var rc = [24]uint64{
		0x0000000000000001, 0x0000000000008082,
		0x800000000000808a, 0x8000000080008000,
		0x000000000000808b, 0x0000000080000001,
		0x8000000080008081, 0x8000000000008009,
		0x000000000000008a, 0x0000000000000088,
		0x0000000080008009, 0x000000008000000a,
		0x000000008000808b, 0x800000000000008b,
		0x8000000000008089, 0x8000000000008003,
		0x8000000000008002, 0x8000000000000080,
		0x000000000000800a, 0x800000008000000a,
		0x8000000080008081, 0x8000000000008080,
		0x0000000080000001, 0x8000000080008008,
	}
	var piln = [24]int{
		10, 7, 11, 17, 18, 3, 5, 16,
		8, 21, 24, 4, 15, 23, 19, 13,
		12, 2, 20, 14, 22, 9, 6, 1,
	}
	var rotc = [24]int{
		1, 3, 6, 10, 15, 21, 28, 36,
		45, 55, 2, 14, 27, 41, 56, 8,
		25, 43, 62, 18, 39, 61, 20, 44,
	}

	var bc [5]uint64

	for round := 0; round < 24; round++ {
		// θ
		for i := 0; i < 5; i++ {
			bc[i] = st[i] ^ st[i+5] ^ st[i+10] ^ st[i+15] ^ st[i+20]
		}
		for i := 0; i < 5; i++ {
			t := bc[(i+4)%5] ^ ((bc[(i+1)%5] << 1) | (bc[(i+1)%5] >> 63))
			for j := 0; j < 25; j += 5 {
				st[j+i] ^= t
			}
		}
		// ρ + π
		t := st[1]
		for i := 0; i < 24; i++ {
			j := piln[i]
			bc[0] = st[j]
			r := uint(rotc[i])
			st[j] = (t << r) | (t >> (64 - r))
			t = bc[0]
		}
		// χ
		for j := 0; j < 25; j += 5 {
			for i := 0; i < 5; i++ {
				bc[i] = st[j+i]
			}
			for i := 0; i < 5; i++ {
				st[j+i] ^= (^bc[(i+1)%5]) & bc[(i+2)%5]
			}
		}
		// ι
		st[0] ^= rc[round]
	}
}
