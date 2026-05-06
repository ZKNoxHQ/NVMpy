// ecrecover_bench_test.go — Reference benchmark for the gas calibration anchor.
//
// The ns/op measured here is the wall-clock cost of a real ecrecover call,
// which has a documented gas cost of 3000 gas (defined in geth's
// PrecompiledContractsHomestead and unchanged since). This pair anchors
// the ns→gas conversion used by benchmark.sh and calibrate.sh:
//
//   1 gas = (ecrecover_ns_per_op / 3000) ns
//
// All other vector benchmarks (BenchmarkGoKernel*, BenchmarkCKernel*,
// BenchmarkCalib_*) are then converted to gas through this same ratio,
// producing a calibrated vecop_gas_table.go.
//
// The signature data below is the standard test vector used in geth's own
// crypto/secp256k1 tests — it produces a deterministic recovery and works
// with the unmodified ecrecover precompile at address 0x01.

package vm

import (
	"encoding/hex"
	"testing"

	"github.com/ethereum/go-ethereum/common"
)

// BenchmarkRefEcrecover invokes the ecrecover precompile (address 0x01)
// with a known-valid signature. The benchmark name is matched by the
// regex `BenchmarkRefEcrecover\S*` in benchmark.sh / calibrate.sh.
func BenchmarkRefEcrecover(b *testing.B) {
	// Standard go-ethereum test vector for ecrecover:
	//   hash || v(32B padded) || r || s
	// = 128 bytes total
	input, err := hex.DecodeString(
		"38d18acb67d25c8bb9942764b62f18e17054f66a817bd4295423adf9ed98873e" + // hash
			"000000000000000000000000000000000000000000000000000000000000001b" + // v = 27
			"38d18acb67d25c8bb9942764b62f18e17054f66a817bd4295423adf9ed98873e" + // r
			"789d1dd423d25f0772d2748d60f7e4b81bb14d086eba8e8e8efb6dcff8a4ae02") // s
	if err != nil {
		b.Fatalf("decode input: %v", err)
	}

	// Resolve the ecrecover precompile from the active set.
	// We try several maps to cover any geth fork (Cancun, Prague, Osaka, …).
	addr := common.BytesToAddress([]byte{0x01})
	var pc PrecompiledContract

	// Try the maps that exist in this geth, in order of recency.
	// Each lookup is guarded so the file compiles even if some maps are absent.
	if c, ok := lookupEcrecover(addr); ok {
		pc = c
	}

	if pc == nil {
		b.Fatal("ecrecover precompile not found at 0x01")
	}

	gas := pc.RequiredGas(input) // sanity: should be 3000
	if gas != 3000 {
		b.Logf("warning: ecrecover RequiredGas=%d, expected 3000", gas)
	}

	b.ResetTimer()
	b.ReportAllocs()
	for i := 0; i < b.N; i++ {
		_, err := pc.Run(input)
		if err != nil {
			b.Fatalf("ecrecover Run: %v", err)
		}
	}
}

// lookupEcrecover finds the ecrecover precompile in whichever map is
// available in this geth build. We probe maps in reverse-chronological
// order (newest fork first), stopping at the first hit.
func lookupEcrecover(addr common.Address) (PrecompiledContract, bool) {
	for _, m := range allPrecompileMaps() {
		if c, ok := m[addr]; ok {
			return c, true
		}
	}
	return nil, false
}

// allPrecompileMaps returns the precompile maps available in this geth
// build. Maps that don't exist (e.g. a future fork) simply aren't listed.
// We keep this list short and cover only stable forks.
func allPrecompileMaps() []map[common.Address]PrecompiledContract {
	return []map[common.Address]PrecompiledContract{
		PrecompiledContractsCancun,
		PrecompiledContractsBerlin,
		PrecompiledContractsByzantium,
		PrecompiledContractsHomestead,
	}
}
