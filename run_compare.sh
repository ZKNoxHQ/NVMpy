#!/usr/bin/env bash
# =============================================================================
# run_compare.sh — Build geth with precompile+opcode, compare NTT gas
#
# Integrates VECOP precompile (0x20) + opcode (0x4c) into geth, builds,
# deploys both FalconNTT implementations, runs tests, compares gas.
#
# Usage:  ./run_compare.sh [GETH_DIR]
# Run from NVMpy/ root.
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GETH_DIR="${1:-$HOME/go-ethereum}"
VMDIR="$GETH_DIR/core/vm"
SOLIDITY_DIR="$SCRIPT_DIR/solidity"
OPCODE_DIR="$SCRIPT_DIR/opcode"
GETH_PORT=8561
GETH_PID=""
GETH_DATA_DIR=""
PASS=0; FAIL=0

BOLD='\033[1m'; G='\033[0;32m'; R='\033[0;31m'; C='\033[0;36m'; NC='\033[0m'
ok()   { echo -e "  ${G}PASS${NC}  $1"; PASS=$((PASS+1)); }
fail() { echo -e "  ${R}FAIL${NC}  $1"; [ -n "${2:-}" ] && echo "        $2"; FAIL=$((FAIL+1)); }
info() { echo -e "  ${C}  ..${NC}  $1"; }
die()  { echo -e "  ${R} ERR${NC}  $*"; exit 1; }

cleanup() {
    [ -n "$GETH_PID" ] && kill "$GETH_PID" 2>/dev/null; wait "$GETH_PID" 2>/dev/null || true
    [ -n "$GETH_DATA_DIR" ] && rm -rf "$GETH_DATA_DIR" 2>/dev/null || true
}
trap cleanup EXIT

[ -f "$VMDIR/evm.go" ] || die "Not a geth tree: $GETH_DIR"
for t in forge cast jq python3; do command -v "$t" &>/dev/null || die "Missing: $t"; done

echo ""
echo -e "${BOLD}═══════════════════════════════════════════════════════${NC}"
echo -e "${BOLD}  NVMpy — Precompile vs Opcode NTT Comparison${NC}"
echo -e "${BOLD}═══════════════════════════════════════════════════════${NC}"
echo ""

# ═════════════════════════════════════════════════════════════════
#  Step 1: Integrate precompile (0x20)
# ═════════════════════════════════════════════════════════════════
echo -e "${BOLD}── Step 1 : Integrate precompile (0x20) ──${NC}"

cp "$SCRIPT_DIR/precompile/contracts_vecop.go"     "$VMDIR/"
cp "$SCRIPT_DIR/precompile/contracts_vecop_run.go"  "$VMDIR/"
info "Copied Go precompile files"

CONTRACTS="$VMDIR/contracts.go"
if ! grep -q 'vecOpPrecompile' "$CONTRACTS"; then
    for MAP in PrecompiledContractsOsaka PrecompiledContractsPrague PrecompiledContractsCancun; do
        AL=$(grep -n "$MAP = PrecompiledContracts{" "$CONTRACTS" | head -1 | cut -d: -f1)
        [ -n "$AL" ] && break
    done
    if [ -n "${AL:-}" ]; then
        CL=$(awk -v s="$AL" 'NR>=s{d+=gsub(/{/,"{");d-=gsub(/}/,"}")}NR>s&&d<=0{print NR;exit}' "$CONTRACTS")
        E='	common.BytesToAddress([]byte{0x20}): &vecOpPrecompile{}, // VECOP precompile'
        sed -i "${CL}i\\${E}" "$CONTRACTS"
        info "Registered precompile in $MAP"
    fi
else
    info "Precompile already registered"
fi
ok "Precompile ready"

# ═════════════════════════════════════════════════════════════════
#  Step 2: Integrate opcode (0x4c) — uses existing integrate_vecop.sh
#          then replace instructions_vecop.go with our fixed version
# ═════════════════════════════════════════════════════════════════
echo ""
echo -e "${BOLD}── Step 2 : Integrate opcode (0x4c) ──${NC}"

if [ -f "$OPCODE_DIR/integrate_vecop.sh" ]; then
    bash "$OPCODE_DIR/integrate_vecop.sh" "$GETH_DIR" 2>&1 | tail -5
    info "Base opcode integration done"
else
    info "No opcode/ dir — doing inline integration"

    # Copy C kernel
    cp "$SCRIPT_DIR/precompile/precompile_fast.c" "$VMDIR/vecop_avx2.c"
    cp "$SCRIPT_DIR/precompile/precompile_fast.h" "$VMDIR/vecop_avx2.h"

    # Add opcode constant if missing
    OPCODES_FILE="$VMDIR/opcodes.go"
    if ! grep -q "VECOP" "$OPCODES_FILE"; then
        ANCHOR='SELFBALANCE OpCode = 0x47'
        if grep -q "$ANCHOR" "$OPCODES_FILE"; then
            sed -i "s|$ANCHOR|$ANCHOR\n\tVECOP      OpCode = 0x4c // VECOP: vectorised arithmetic|" "$OPCODES_FILE"
        fi
        NAMES_ANCHOR='SELFBALANCE: "SELFBALANCE",'
        if grep -q "$NAMES_ANCHOR" "$OPCODES_FILE"; then
            sed -i "s|$NAMES_ANCHOR|$NAMES_ANCHOR\n\tVECOP:      \"VECOP\",|" "$OPCODES_FILE"
        fi
        info "Added VECOP to opcodes.go"
    fi

    # Gas constants
    PARAMS="$GETH_DIR/params/protocol_params.go"
    if ! grep -q "VecopBaseGas" "$PARAMS"; then
        sed -i "/Bn256PairingBaseGas\|EcrecoverGas/a\\\\n\t// VECOP opcode\n\tVecopBaseGas uint64 = 8\n\tVecopPerElem uint64 = 1" "$PARAMS"
        info "Added gas constants"
    fi

    # Wire into jump table
    JT_FILE="$VMDIR/jump_table.go"
    if ! grep -q "opVecop" "$JT_FILE"; then
        TARGET_FN="newCancunInstructionSet"
        grep -q "newPragueInstructionSet" "$JT_FILE" && TARGET_FN="newPragueInstructionSet"
        python3 - "$JT_FILE" "$TARGET_FN" << 'PYEOF'
import sys, re
path, fn = sys.argv[1], sys.argv[2]
with open(path) as f: src = f.read()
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
fn_start = src.find(f'func {fn}(')
if fn_start == -1: fn_start = src.find(f'func {fn} (')
if fn_start == -1: sys.exit(1)
depth, fn_end = 0, -1
for i in range(fn_start, len(src)):
    if src[i] == '{': depth += 1
    elif src[i] == '}':
        depth -= 1
        if depth == 0: fn_end = i; break
fn_body = src[fn_start:fn_end]
last_ret = -1
for m in re.finditer(r'\n[ \t]*return[ \t]', fn_body): last_ret = m.start()
if last_ret == -1: sys.exit(1)
pos = fn_start + last_ret + 1
with open(path, 'w') as f: f.write(src[:pos] + injection + src[pos:])
print(f"  Injected VECOP into {fn}")
PYEOF
        info "Wired into jump_table.go"
    fi
fi

# Now replace instructions_vecop.go with our patched version (WHERE + byte-swap)
cp "$SCRIPT_DIR/precompile/instructions_vecop.go" "$VMDIR/instructions_vecop.go"
info "Installed patched instructions_vecop.go (WHERE + byte-swap)"

# Ensure C files are consistent (no duplicates)
rm -f "$VMDIR/precompile_fast.c" "$VMDIR/precompile_fast.h"
cp "$SCRIPT_DIR/precompile/precompile_fast.c" "$VMDIR/vecop_avx2.c"
cp "$SCRIPT_DIR/precompile/precompile_fast.h" "$VMDIR/vecop_avx2.h"

ok "Opcode ready"

# ═════════════════════════════════════════════════════════════════
#  Step 3: Build geth
# ═════════════════════════════════════════════════════════════════
echo ""
echo -e "${BOLD}── Step 3 : Build geth (CGO_ENABLED=1) ──${NC}"
cd "$GETH_DIR"
CGO_ENABLED=1 make geth 2>&1 | tail -3
GETH_BIN="$GETH_DIR/build/bin/geth"
[ -x "$GETH_BIN" ] || die "geth not built"
ok "geth built"

# ═════════════════════════════════════════════════════════════════
#  Step 4: Start geth
# ═════════════════════════════════════════════════════════════════
echo ""
echo -e "${BOLD}── Step 4 : Start geth ──${NC}"
GETH_DATA_DIR="$(mktemp -d /tmp/nvmpy-cmp-XXXXXX)"
"$GETH_BIN" --dev --dev.period=0 --dev.gaslimit 500000000 --rpc.gascap 0 \
    --http --http.port="$GETH_PORT" --http.api="eth,net,web3,personal" \
    --datadir="$GETH_DATA_DIR" --verbosity=1 2>"$GETH_DATA_DIR/geth.log" &
GETH_PID=$!
RPC="http://127.0.0.1:$GETH_PORT"
for i in $(seq 1 30); do
    cast block-number --rpc-url "$RPC" &>/dev/null 2>&1 && break
    sleep 0.5; [ "$i" -eq 30 ] && die "geth timeout"
done
ACCOUNT=$(cast rpc --rpc-url "$RPC" eth_accounts | jq -r '.[0]')
ok "geth ready ($ACCOUNT)"

# ═════════════════════════════════════════════════════════════════
#  Step 5: Compile + Deploy
# ═════════════════════════════════════════════════════════════════
echo ""
echo -e "${BOLD}── Step 5 : Compile & deploy ──${NC}"
cd "$SOLIDITY_DIR"

# Clean stale opcode files from default src/ (may be left from previous unzip)
rm -f src/FalconNTT_Fwd_Opcode.sol

# Pass 1: default profile (no via_ir) — precompile contracts
forge build --force 2>&1 | tail -3
ok "forge build (default, no via_ir)"

# Pass 2: opcode contracts (via_ir for verbatim)
FOUNDRY_PROFILE=opcode forge build --force --via-ir 2>&1 | tail -3
ok "forge build (opcode, via_ir)"

deploy() {
    # $1 = contract name, $2 = profile (default or opcode)
    local profile="${2:-default}"
    local bc
    if [ "$profile" = "opcode" ]; then
        bc=$(FOUNDRY_PROFILE=opcode forge inspect "$1" bytecode 2>/dev/null | tr -d '[:space:]')
    else
        bc=$(forge inspect "$1" bytecode 2>/dev/null | tr -d '[:space:]')
    fi
    [ -n "$bc" ] || { echo ""; return 1; }
    local out
    for _a in 1 2 3; do
        out=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked \
            --create "$bc" --json 2>&1) && break; sleep 2
    done
    echo "$out" | python3 -c "
import sys,json
try: d=json.load(sys.stdin); print(d.get('contractAddress') or '')
except: print('')" 2>/dev/null | tr -d '[:space:]'
}

PACKED=$(deploy FalconNTT_Packed default) && ok "FalconNTT_Packed   → $PACKED" || die "deploy Packed"
OPCODE=$(deploy FalconNTT_Fwd_Opcode opcode) && ok "FalconNTT_Opcode   → $OPCODE" || die "deploy Opcode"
YUL=$(deploy FalconNTT_Yul default 2>/dev/null) && ok "FalconNTT_Yul      → $YUL" \
    || { YUL=""; info "FalconNTT_Yul not available"; }
sleep 1

# ═════════════════════════════════════════════════════════════════
#  Step 6: Correctness tests — precompile NTT
# ═════════════════════════════════════════════════════════════════
echo ""
echo -e "${BOLD}── Step 6 : Precompile NTT tests ──${NC}"

run_test() {
    local r=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$1" "${2}()" 2>&1) || true
    if echo "$r" | grep -qi "revert\|error\|Error"; then
        fail "$3" "$(echo "$r" | head -1 | cut -c1-80)"
    else ok "$3"; fi
}

run_test "$PACKED" "testRoundtrip"       "Roundtrip (precompile)"
run_test "$PACKED" "testZero"            "Zero (precompile)"
run_test "$PACKED" "testLinearity"       "Linearity (precompile)"
run_test "$PACKED" "testConvolution"     "Convolution (precompile)"

# ═════════════════════════════════════════════════════════════════
#  Step 7: Correctness — opcode NTT (cross-check vs precompile)
# ═════════════════════════════════════════════════════════════════
echo ""
echo -e "${BOLD}── Step 7 : Opcode NTT cross-check ──${NC}"

POLY_ARGS=""
for i in $(seq 0 511); do
    POLY_ARGS="${POLY_ARGS}${POLY_ARGS:+,}$(( (i * 37 + 5) % 12289 ))"
done

info "Forward: precompile vs opcode..."
FWD_P=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" \
    "$PACKED" "nttForward(uint256[])(uint256[])" "[$POLY_ARGS]" 2>&1 || echo "ERROR")
FWD_O=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" \
    "$OPCODE" "nttForward(uint256[])(uint256[])" "[$POLY_ARGS]" 2>&1 || echo "ERROR")

if [ "$FWD_P" = "ERROR" ]; then
    fail "Precompile forward failed"
elif [ "$FWD_O" = "ERROR" ]; then
    fail "Opcode forward failed"
elif [ "$FWD_P" = "$FWD_O" ]; then
    ok "Forward: Opcode == Precompile"
else
    fail "Forward: Opcode != Precompile"
    echo "    Precompile: $(echo "$FWD_P" | head -c 120)..."
    echo "    Opcode:     $(echo "$FWD_O" | head -c 120)..."
fi

# ═════════════════════════════════════════════════════════════════
#  Step 8: Gas comparison
# ═════════════════════════════════════════════════════════════════
echo ""
echo -e "${BOLD}── Step 8 : Gas benchmarks ──${NC}"
echo ""

bench() {
    [ -z "$1" ] && { echo ""; return; }
    local raw=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" \
        "$1" "${2}()(uint256)" 2>&1 || true)
    python3 -c "
v='${raw}'.split()[0].strip()
try: print(int(v,16) if v.startswith('0x') else int(v))
except: print('')
" 2>/dev/null || echo ""
}

G_PRE_FWD=$(bench "$PACKED" "gasNttForward")
G_PRE_INV=$(bench "$PACKED" "gasNttInverse")
G_OPC_FWD=$(bench "$OPCODE" "gasNttForward")
G_YUL_FWD=$(bench "${YUL:-}" "gasNttFwdYul")
G_YUL_INV=$(bench "${YUL:-}" "gasNttInvYul")

echo -e "${BOLD}  ┌────────────────┬──────────────┬──────────────┬──────────────┐${NC}"
echo -e "${BOLD}  │                │  Pure Yul    │  Precompile  │   Opcode     │${NC}"
echo -e "${BOLD}  ├────────────────┼──────────────┼──────────────┼──────────────┤${NC}"
printf   "  │ NTT forward    │ %12s │ %12s │ %12s │\n" "${G_YUL_FWD:-n/a}" "${G_PRE_FWD:-err}" "${G_OPC_FWD:-err}"
printf   "  │ NTT inverse    │ %12s │ %12s │ %12s │\n" "${G_YUL_INV:-n/a}" "${G_PRE_INV:-err}" "n/a"
echo -e "${BOLD}  └────────────────┴──────────────┴──────────────┴──────────────┘${NC}"

if [ -n "$G_YUL_FWD" ] && [ -n "$G_PRE_FWD" ] && [ -n "$G_OPC_FWD" ] && \
   [ "$G_PRE_FWD" -gt 0 ] 2>/dev/null && [ "$G_OPC_FWD" -gt 0 ] 2>/dev/null; then
    R_PRE=$(python3 -c "print(f'{int(${G_YUL_FWD})/int(${G_PRE_FWD}):.1f}')")
    R_OPC=$(python3 -c "print(f'{int(${G_YUL_FWD})/int(${G_OPC_FWD}):.1f}')")
    DIFF=$(python3 -c "print(f'{int(${G_PRE_FWD})-int(${G_OPC_FWD})}')")
    echo ""
    echo -e "  ${G}Precompile: ${R_PRE}× vs Yul${NC}"
    echo -e "  ${G}Opcode:     ${R_OPC}× vs Yul${NC}"
    echo -e "  ${G}Savings:    ${DIFF} gas (precompile → opcode)${NC}"
fi

echo ""
echo -e "${BOLD}═══════════════════════════════════════════════════════${NC}"
echo -e "${BOLD}  Results: $PASS passed, $FAIL failed${NC}"
echo -e "${BOLD}═══════════════════════════════════════════════════════${NC}"
echo ""
[ "$FAIL" -gt 0 ] && exit 1 || true
