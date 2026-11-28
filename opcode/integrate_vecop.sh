#!/usr/bin/env bash
# =============================================================================
# integrate_vecop.sh -- Injects VECOP (0x4c) as a native EVM opcode in Geth
#
# Usage:
#   ./integrate_vecop.sh [GETH_DIR]
#
# GETH_DIR defaults to ~/go-ethereum.
# The VECOP core (contracts_vecop.go, run files, gas table, C kernel) is taken
# from ../precompile; the opcode has no C file of its own.
#
# Gas model: memory expansion + VecopLookupGas(op, N) (precompile table)
# Stack ABI (top -> bottom, 6 pops, 1 push):
#   inOffset | inLen | outOffset | inBit | op | mod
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
for f in precompile/precompile_fast.c precompile/contracts_vecop.go opcode/instructions_vecop.go; do
    if [ ! -f "$SCRIPT_DIR/../$f" ]; then
        echo "Missing $f"
        exit 1
    fi
done

OPCODE_HEX="0x4c"
VECOP_GAS_BASE=8
VECOP_GAS_PER_ELEM=1

echo "Geth directory : $GETH_DIR"
echo "VECOP opcode   : $OPCODE_HEX"
echo "Gas model      : memory expansion + VecopLookupGas(op, N)"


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
for fname in ('instructions_vecop.go', 'instructions_vecop_test.go', 'vecop_avx2.c', 'vecop_avx2.h'):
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

# ── Step 1 : Shared VECOP core (same files as the precompile) ─────────────────
# The opcode calls vecOpExecBE and VecopLookupGas from contracts_vecop.go:
# pure Go, or C/AVX2 (vecop_avx2.c) when built with -tags vecop_avx2.
echo ""
echo "-- Step 1 : Shared VECOP core --"
PARENT_DIR="$(dirname "$SCRIPT_DIR")"
source "$PARENT_DIR/nvmpy_env.sh"
VMDIR="$GETH_DIR/core/vm"
for f in contracts_vecop.go contracts_vecop_run.go contracts_vecop_run_avx2.go vecop_gas_table.go; do
    cp "$PARENT_DIR/precompile/$f" "$VMDIR/"
done
for f in contracts_vecop_spec_test.go contracts_vecop_exec_test.go; do
    cp "$PARENT_DIR/precompile/tests/$f" "$VMDIR/"
done
rm -f "$VMDIR/precompile_fast.c" "$VMDIR/precompile_fast.h"
if echo "$VECOP_GO_TAGS" | grep -q vecop_avx2; then
    cp "$PARENT_DIR/precompile/precompile_fast.c" "$VMDIR/vecop_avx2.c"
    cp "$PARENT_DIR/precompile/precompile_fast.h" "$VMDIR/vecop_avx2.h"
    cp "$PARENT_DIR/precompile/contracts_vecop_ckernel.go" "$VMDIR/"
    echo "   core/vm: VECOP core + C/AVX2 kernel (build with -tags $VECOP_GO_TAGS)"
else
    rm -f "$VMDIR/vecop_avx2.c" "$VMDIR/vecop_avx2.h" "$VMDIR/contracts_vecop_ckernel.go"
    echo "   core/vm: VECOP core, pure Go"
fi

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
echo "-- Step 4 : Copy core/vm/instructions_vecop.go --"

if [ -f "$PARENT_DIR/opcode/instructions_vecop.go" ]; then
    cp "$PARENT_DIR/opcode/instructions_vecop.go" "$PARENT_DIR/opcode/instructions_vecop_test.go" "$GETH_DIR/core/vm/"
    echo "   core/vm/instructions_vecop.go (+ _test)  OK"
else
    echo "   ERROR: opcode/instructions_vecop.go not found"
    exit 1
fi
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
    "\t\tminStack:    minStack(6, 1),\n"
    "\t\tmaxStack:    maxStack(6, 1),\n"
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
echo " Stack:  inOffset | inLen | outOffset | inBit | op | mod"
echo " Gas:    memory expansion + VecopLookupGas(op, N)  (N = inLen / 8)"
