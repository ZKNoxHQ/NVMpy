#!/usr/bin/env bash
# =============================================================================
# integrate_vecop.sh -- Injects VECOP (0x4c) as a native EVM opcode in Geth
#
# Usage:
#   ./integrate_vecop.sh [GETH_DIR]
#
# GETH_DIR defaults to ~/go-ethereum.
# precompile_fast.c and precompile_fast.h must be next to this script.
#
# Gas model: 8 + N  (N = number of uint32 element pairs)
# Stack ABI (top -> bottom, 8 pops, 1 push):
#   inOffset | inLen | outOffset | inBit | outBit | side | op | mod
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GETH_DIR="${1:-$HOME/go-ethereum}"

# ── Sanity checks ─────────────────────────────────────────────────────────────
if [ ! -f "$GETH_DIR/core/vm/opcodes.go" ]; then
    echo "Not a Geth directory: $GETH_DIR"
    echo "Usage: $0 [GETH_DIR]"
    exit 1
fi
for f in precompile_fast.c precompile_fast.h; do
    if [ ! -f "$SCRIPT_DIR/$f" ]; then
        echo "Missing $f next to the script"
        exit 1
    fi
done

OPCODE_HEX="0x4c"
VECOP_GAS_BASE=8
VECOP_GAS_PER_ELEM=1

echo "Geth directory : $GETH_DIR"
echo "VECOP opcode   : $OPCODE_HEX"
echo "Gas model      : $VECOP_GAS_BASE + N"


# ── Step 0 : Clean any previous (broken) VECOP integration ───────────────────
echo ""
echo "-- Step 0 : Clean previous VECOP artifacts --"

python3 - "$GETH_DIR" << 'PYEOF'
import sys, re, os

geth = sys.argv[1]
changed = []

# ── opcodes.go : remove ALL VECOP lines (wrong opcode values) ─────────────────
p = os.path.join(geth, 'core/vm/opcodes.go')
with open(p) as f:
    lines = f.readlines()
clean = [l for l in lines if 'VECOP' not in l]
if len(clean) != len(lines):
    with open(p, 'w') as f:
        f.writelines(clean)
    changed.append(f'  opcodes.go        removed {len(lines)-len(clean)} VECOP line(s)')

# ── jump_table.go : remove the instructionSet[VECOP] block ────────────────────
p = os.path.join(geth, 'core/vm/jump_table.go')
with open(p) as f:
    src = f.read()
new_src = re.sub(
    r'\n\tinstructionSet\[VECOP\] = &operation\{[^}]*\}\n',
    '\n',
    src,
    flags=re.DOTALL
)
if new_src != src:
    with open(p, 'w') as f:
        f.write(new_src)
    changed.append('  jump_table.go     removed instructionSet[VECOP] block')

# ── params/protocol_params.go : remove Vecop gas constants ────────────────────
p = os.path.join(geth, 'params/protocol_params.go')
with open(p) as f:
    lines = f.readlines()
vecop_markers = ('VecopBaseGas', 'VecopPerElem', '// VECOP opcode')
clean = [l for l in lines if not any(m in l for m in vecop_markers)]
if len(clean) != len(lines):
    with open(p, 'w') as f:
        f.writelines(clean)
    changed.append(f'  protocol_params.go removed {len(lines)-len(clean)} Vecop line(s)')

# ── core/vm generated files ───────────────────────────────────────────────────
for fname in ('instructions_vecop.go', 'vecop_avx2.c', 'vecop_avx2.h'):
    p = os.path.join(geth, 'core/vm', fname)
    if os.path.exists(p):
        os.remove(p)
        changed.append(f'  core/vm/{fname:<30} deleted')

if changed:
    print("   Cleaned:")
    for l in changed:
        print(l)
else:
    print("   Nothing to clean -- fresh tree")
PYEOF

# ── Step 1 : Copy C kernel ────────────────────────────────────────────────────
echo ""
echo "-- Step 1 : Copy AVX2 kernel --"
cp "$SCRIPT_DIR/precompile_fast.c" "$GETH_DIR/core/vm/vecop_avx2.c"
cp "$SCRIPT_DIR/precompile_fast.h" "$GETH_DIR/core/vm/vecop_avx2.h"
echo "   core/vm/vecop_avx2.c  OK"
echo "   core/vm/vecop_avx2.h  OK"

# ── Step 2 : Add opcode constant ──────────────────────────────────────────────
echo ""
echo "-- Step 2 : Register opcode in opcodes.go --"
OPCODES_FILE="$GETH_DIR/core/vm/opcodes.go"

if grep -q "VECOP" "$OPCODES_FILE"; then
    echo "   VECOP already present -- skipping"
else
    # Try anchors from most-specific (newest opcode in 0x4x range) to fallback
    ANCHOR='SLOTNUM     OpCode = 0x4b'
    grep -q "$ANCHOR" "$OPCODES_FILE" || ANCHOR='BLOBBASEFEE OpCode = 0x4a'
    grep -q "$ANCHOR" "$OPCODES_FILE" || ANCHOR='BLOBHASH    OpCode = 0x49'
    grep -q "$ANCHOR" "$OPCODES_FILE" || ANCHOR='SELFBALANCE OpCode = 0x47'
    if grep -q "$ANCHOR" "$OPCODES_FILE"; then
        sed -i "s|$ANCHOR|$ANCHOR\n\tVECOP      OpCode = $OPCODE_HEX // VECOP: vectorised arithmetic (EIP-XXXX)|" "$OPCODES_FILE"
        echo "   Inserted VECOP after SELFBALANCE  OK"
    else
        sed -i "/^\/\/ 0x5.range/i\\\tVECOP OpCode = $OPCODE_HEX" "$OPCODES_FILE"
        echo "   Inserted VECOP (fallback)  OK"
    fi
    NAMES_ANCHOR='SELFBALANCE: "SELFBALANCE",'
    if grep -q "$NAMES_ANCHOR" "$OPCODES_FILE"; then
        sed -i "s|$NAMES_ANCHOR|$NAMES_ANCHOR\n\tVECOP:      \"VECOP\",|" "$OPCODES_FILE"
        echo "   Added name string VECOP  OK"
    fi
fi

# ── Step 3 : Gas constants ─────────────────────────────────────────────────────
# Python script handles:
#   - deduplication of any duplicate declarations left by a previous broken run
#   - idempotent insert if constants are absent
echo ""
echo "-- Step 3 : Gas constants in params/protocol_params.go --"

python3 - "$GETH_DIR/params/protocol_params.go" "$VECOP_GAS_BASE" "$VECOP_GAS_PER_ELEM" << 'PYEOF'
import sys

path = sys.argv[1]
base = sys.argv[2]
per  = sys.argv[3]

with open(path) as f:
    lines = f.readlines()

# Remove ALL existing Vecop lines (cleans up duplicates from failed runs)
vecop_markers = ('VecopBaseGas', 'VecopPerElem', '// VECOP opcode')
clean = [l for l in lines if not any(m in l for m in vecop_markers)]
had_duplicates = len(clean) < len(lines)

# Insert one clean block after the first matching anchor
snippet = [
    '\n',
    '\t// VECOP opcode (EIP-XXXX)\n',
    f'\tVecopBaseGas uint64 = {base} // flat cost\n',
    f'\tVecopPerElem uint64 = {per}  // per element-pair cost\n',
]

anchors = ['Bn256PairingBaseGas', 'Bn256ScalarMulGas', 'Bn256AddGas', 'EcrecoverGas']
inserted = False
for anchor in anchors:
    for i, line in enumerate(clean):
        if anchor in line:
            clean = clean[:i+1] + snippet + clean[i+1:]
            inserted = True
            break
    if inserted:
        break

if not inserted:
    # Fallback: before the last ')' line in the file
    for i in range(len(clean)-1, -1, -1):
        if clean[i].strip() == ')':
            clean = clean[:i] + snippet + clean[i:]
            inserted = True
            break

with open(path, 'w') as f:
    f.writelines(clean)

if had_duplicates:
    print('   Removed duplicate declarations, rewrote clean block  OK')
else:
    print('   VecopBaseGas, VecopPerElem added  OK')
PYEOF

# ── Step 4 : Instruction implementation ──────────────────────────────────────
echo ""
echo "-- Step 4 : Create core/vm/instructions_vecop.go --"

cat > "$GETH_DIR/core/vm/instructions_vecop.go" << 'GOEOF'
// instructions_vecop.go -- VECOP opcode (0x49) EVM handler
// CGo bridge to the AVX2 Barrett-reduction kernel in vecop_avx2.c

package vm

// #cgo CFLAGS: -mavx2 -O3 -march=native
// #include "vecop_avx2.h"
// #include <stdlib.h>
import "C"
import (
	"encoding/binary"
	"math/bits"
	"unsafe"

	"github.com/ethereum/go-ethereum/params"
	"github.com/holiman/uint256"
)

// gasVecop: gas = VecopBaseGas + N  (N = inLen/8 element pairs)
func gasVecop(evm *EVM, contract *Contract, stack *Stack, mem *Memory, memExpansion uint64) (uint64, error) {
	inLen := stack.Back(1).Uint64()
	N := inLen / 8
	return params.VecopBaseGas + N*params.VecopPerElem, nil
}

// memoryVecop: conservative upper bound = outOffset + inLen
func memoryVecop(stack *Stack) (uint64, bool) {
	outOffset := stack.Back(2).Uint64()
	inLen := stack.Back(1).Uint64()
	end, overflow := uint256.NewInt(outOffset).AddOverflow(
		uint256.NewInt(outOffset), uint256.NewInt(inLen))
	if overflow {
		return 0, true
	}
	return end.Uint64(), false
}

// opVecop is the EVM instruction handler for VECOP (0x4c).
//
// Pops (8 items, top -> bottom):
//   inOffset    -- memory offset of input  (2*N uint32s)
//   inLen       -- byte length of input    (= 8*N, N must be power of 2)
//   outOffset   -- memory offset of output
//   inIndexBit  -- gather  index bit
//   outIndexBit -- scatter index bit
//   outSide     -- scatter side (0 or 1)
//   op          -- 0=ADD 1=SUB 2=MUL 3=DOT
//   modulus     -- Barrett modulus; 0 = no reduction
//
// Pushes: 0 on success, 1 on invalid input.
func opVecop(pc *uint64, evm *EVM, scope *ScopeContext) ([]byte, error) {
	inOffsetU  := scope.Stack.pop()
	inLenU     := scope.Stack.pop()
	outOffsetU := scope.Stack.pop()
	inBitU     := scope.Stack.pop()
	outBitU    := scope.Stack.pop()
	outSideU   := scope.Stack.pop()
	opU        := scope.Stack.pop()
	modulusU   := scope.Stack.pop()

	inOffset  := inOffsetU.Uint64()
	inLen     := inLenU.Uint64()
	outOffset := outOffsetU.Uint64()
	inBit     := uint32(inBitU.Uint64())
	outBit    := uint32(outBitU.Uint64())
	outSide   := uint32(outSideU.Uint64())
	op        := C.vecop_t(opU.Uint64())
	modulus   := uint32(modulusU.Uint64())

	// Validate: inLen must be non-zero, multiple of 8, and N a power of 2
	if inLen == 0 || inLen%8 != 0 || bits.OnesCount64(inLen/8) != 1 {
		scope.Stack.push(uint256.NewInt(1))
		return nil, nil
	}
	N := inLen / 8

	inData  := scope.Memory.GetCopy(inOffset, inLen)
	outData := make([]byte, inLen)

	C.vecop_precompile_avx2(
		(*C.uint32_t)(unsafe.Pointer(&inData[0])),
		(*C.uint32_t)(unsafe.Pointer(&outData[0])),
		C.size_t(N),
		C.uint32_t(inBit),
		C.uint32_t(outBit),
		C.uint32_t(outSide),
		op,
		C.uint32_t(modulus),
	)

	scope.Memory.Set(outOffset, inLen, outData)
	scope.Stack.push(uint256.NewInt(0))
	return nil, nil
}

// uint32sToBytes converts a uint32 slice to little-endian bytes.
func uint32sToBytes(u []uint32) []byte {
	b := make([]byte, len(u)*4)
	for i, v := range u {
		binary.LittleEndian.PutUint32(b[i*4:], v)
	}
	return b
}

var _ = binary.LittleEndian
GOEOF

echo "   core/vm/instructions_vecop.go  OK"

# ── Step 5 : Wire into jump table ─────────────────────────────────────────────
echo ""
echo "-- Step 5 : Wire VECOP into jump_table.go --"
JT_FILE="$GETH_DIR/core/vm/jump_table.go"

if grep -q "opVecop" "$JT_FILE"; then
    echo "   VECOP already in jump_table.go -- skipping"
else
    TARGET_FN="newCancunInstructionSet"
    if grep -q "newPragueInstructionSet" "$JT_FILE"; then
        TARGET_FN="newPragueInstructionSet"
    fi
    echo "   Targeting function: $TARGET_FN"

    python3 - "$JT_FILE" "$TARGET_FN" << 'PYEOF'
import sys, re

path, fn = sys.argv[1], sys.argv[2]
with open(path) as f:
    src = f.read()

injection = (
    "\n\tinstructionSet[VECOP] = &operation{\n"
    "\t\texecute:     opVecop,\n"
    "\t\tdynamicGas:  gasVecop,\n"
    "\t\tconstantGas: 0,\n"
    "\t\tminStack:    minStack(8, 1),\n"
    "\t\tmaxStack:    maxStack(8, 1),\n"
    "\t\tmemorySize:  memoryVecop,\n"
    "\t}\n"
)

# Locate the target function
fn_start = src.find(f'func {fn}(')
if fn_start == -1:
    fn_start = src.find(f'func {fn} (')
if fn_start == -1:
    print(f"  Function {fn} not found -- manual edit needed")
    sys.exit(1)

# Find closing brace via brace counting
depth, fn_end = 0, -1
for i in range(fn_start, len(src)):
    if src[i] == '{':
        depth += 1
    elif src[i] == '}':
        depth -= 1
        if depth == 0:
            fn_end = i
            break

if fn_end == -1:
    print(f"  Could not find closing brace of {fn}")
    sys.exit(1)

fn_body = src[fn_start:fn_end]

# Find the LAST return statement inside the function (handles any return form)
last_return_offset = -1
for m in re.finditer(r'\n[ \t]*return[ \t]', fn_body):
    last_return_offset = m.start()

if last_return_offset == -1:
    print(f"  No return statement found in {fn}")
    sys.exit(1)

insert_pos = fn_start + last_return_offset + 1  # skip the \n, keep return on its own line
new_src = src[:insert_pos] + injection + src[insert_pos:]
with open(path, 'w') as f:
    f.write(new_src)
print(f"  Injected VECOP into {fn}  OK")
PYEOF

fi

# ── Step 6 : CGo guard ────────────────────────────────────────────────────────
echo ""
echo "-- Step 6 : Verify go.mod --"
if grep -q "^module" "$GETH_DIR/go.mod"; then
    echo "   go.mod found  OK"
    echo "   Build with: CGO_ENABLED=1 go build ./cmd/geth"
fi

# ── Step 7 : Smoke-test build ─────────────────────────────────────────────────
echo ""
echo "-- Step 7 : Smoke-test build --"
if (cd "$GETH_DIR" && CGO_ENABLED=1 go build ./core/vm/ 2>&1 | tee /tmp/vecop_build.log | head -40); then
    echo "   go build ./core/vm/  OK"
else
    echo ""
    echo "   Build failed -- see /tmp/vecop_build.log"
    echo "   Common causes:"
    echo "     . gcc/clang missing or no AVX2 support"
    echo "     . Geth API mismatch (Stack.Back, Memory.GetCopy signatures)"
fi

# ── Done ──────────────────────────────────────────────────────────────────────
echo ""
echo "================================================="
echo " VECOP integration complete"
echo "================================================="
echo ""
echo " Files created/modified:"
echo "   core/vm/vecop_avx2.c               (AVX2 kernel)"
echo "   core/vm/vecop_avx2.h               (header)"
echo "   core/vm/instructions_vecop.go      (EVM handler + gas)"
echo "   core/vm/opcodes.go                 (VECOP = $OPCODE_HEX)"
echo "   core/vm/jump_table.go              (dispatch entry)"
echo "   params/protocol_params.go          (gas constants)"
echo ""
echo " Build:  CGO_ENABLED=1 go build ./cmd/geth"
echo " Stack:  inOffset | inLen | outOffset | inBit | outBit | side | op | mod"
echo " Gas:    $VECOP_GAS_BASE + N  (N = inLen / 8)"
