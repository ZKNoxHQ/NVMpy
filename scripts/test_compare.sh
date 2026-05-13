#!/usr/bin/env bash
# =============================================================================
# test_compare.sh — Build geth with precompile+opcode, compare NTT gas
# Usage:  ./test_compare.sh [GETH_DIR]
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/nvmpy_env.sh"
GETH_DIR="${1:-$HOME/go-ethereum}"
VMDIR="$GETH_DIR/core/vm"
SOLIDITY_DIR="$SCRIPT_DIR/solidity"
GETH_PORT=8561
GETH_PID=""
GETH_DATA_DIR=""
PASS=0; FAIL=0

G='\033[0;32m'; R='\033[0;31m'; C='\033[0;36m'; B='\033[1m'; N='\033[0m'
ok()   { echo -e "  ${G}PASS${N}  $1"; PASS=$((PASS+1)); }
fail() { echo -e "  ${R}FAIL${N}  $1"; [ -n "${2:-}" ] && echo "        $2"; FAIL=$((FAIL+1)); }
info() { echo -e "  ${C}  ..${N}  $1"; }
die()  { echo -e "  ${R} ERR${N}  $*"; exit 1; }

cleanup() {
    [ -n "$GETH_PID" ] && kill "$GETH_PID" 2>/dev/null; wait "$GETH_PID" 2>/dev/null || true
    [ -n "$GETH_DATA_DIR" ] && rm -rf "$GETH_DATA_DIR" 2>/dev/null || true
}
trap cleanup EXIT

[ -f "$VMDIR/evm.go" ] || die "Not a geth tree: $GETH_DIR"
for t in forge cast jq python3 solc; do command -v "$t" &>/dev/null || die "Missing: $t"; done

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${N}"
echo -e "${B}  NVMpy — Precompile vs Opcode NTT Comparison${N}"
echo -e "${B}═══════════════════════════════════════════════════════${N}"

# ── Step 1: Integrate precompile (0x20) ──────────────────────────
echo ""
echo -e "${B}── Step 1 : Integrate precompile (0x20) ──${N}"
bash "$SCRIPT_DIR/scripts/gen_default_gas.sh"
(cd "$GETH_DIR" && git checkout core/vm/gas_table.go 2>/dev/null) || true
cp "$SCRIPT_DIR/precompile/contracts_vecop.go"    "$VMDIR/"
cp "$SCRIPT_DIR/precompile/contracts_vecop_run.go" "$VMDIR/"
cp "$SCRIPT_DIR/precompile/contracts_vecop_run_avx2.go" "$VMDIR/"
rm -f "$VMDIR/contracts_vecop_cgo.go"
cp "$SCRIPT_DIR/precompile/vecop_gas_table.go"           "$VMDIR/"
cp "$SCRIPT_DIR/shake/contracts_shake.go" "$VMDIR/" 2>/dev/null || true
CONTRACTS="$VMDIR/contracts.go"
if ! grep -q 'vecOpPrecompile' "$CONTRACTS"; then
    for MAP in PrecompiledContractsOsaka PrecompiledContractsPrague PrecompiledContractsCancun; do
        AL=$(grep -n "$MAP = PrecompiledContracts{" "$CONTRACTS" | head -1 | cut -d: -f1)
        [ -n "$AL" ] && break
    done
    if [ -n "${AL:-}" ]; then
        CL=$(awk -v s="$AL" 'NR>=s{d+=gsub(/{/,"{");d-=gsub(/}/,"}")}NR>s&&d<=0{print NR;exit}' "$CONTRACTS")
        sed -i "${CL}i\\\\tcommon.BytesToAddress([]byte{0x20}): \&vecOpPrecompile{}, // VECOP" "$CONTRACTS"
        info "Registered in $MAP"
    fi
fi
ok "Precompile ready"

# ── Step 2: Integrate opcode (0x4c) ─────────────────────────────
echo ""
echo -e "${B}── Step 2 : Integrate opcode (0x4c) ──${N}"
if [ -f "$SCRIPT_DIR/opcode/integrate_vecop.sh" ]; then
    bash "$SCRIPT_DIR/opcode/integrate_vecop.sh" "$GETH_DIR" 2>&1 | tail -5
fi
cp "$SCRIPT_DIR/opcode/instructions_vecop.go"      "$VMDIR/"
cp "$SCRIPT_DIR/precompile/contracts_vecop_ckernel.go" "$VMDIR/"
rm -f "$VMDIR/precompile_fast.c" "$VMDIR/precompile_fast.h"
cp "$SCRIPT_DIR/precompile/precompile_fast.c" "$VMDIR/vecop_avx2.c"
cp "$SCRIPT_DIR/precompile/precompile_fast.h" "$VMDIR/vecop_avx2.h"
# Patch wrapper to include vecop_avx2.h (idempotent)
sed -i 's/precompile_fast\.h/vecop_avx2.h/' "$VMDIR/contracts_vecop_ckernel.go"
ok "Opcode ready"

# ── Step 3: Build geth ───────────────────────────────────────────
echo ""
echo -e "${B}── Step 3 : Build geth (CGO_ENABLED=1) ──${N}"
cd "$GETH_DIR" && CGO_ENABLED=1 go build -tags "$VECOP_GO_TAGS" -o build/bin/geth ./cmd/geth 2>&1 | tail -3
GETH_BIN="$GETH_DIR/build/bin/geth"
[ -x "$GETH_BIN" ] || die "geth not built"
ok "geth built"

# ── Step 4: Compile Yul (opcode NTTs) ────────────────────────────
echo ""
echo -e "${B}── Step 4 : Compile Yul NTTs ──${N}"
for yf in FalconNTT_Fwd_Opcode FalconNTT_Inv_Opcode; do
    YUL_FILE="$SCRIPT_DIR/opcode/solidity/${yf}.yul"
    [ -f "$YUL_FILE" ] || die "Missing $YUL_FILE"
    SOLC_OUT=$(solc --strict-assembly --optimize --evm-version cancun "$YUL_FILE" 2>&1)
    BIN=$(echo "$SOLC_OUT" | sed -n '/Binary representation:/,/^$/{ /Binary/d; /^$/d; p; }' | tr -d '[:space:]')
    [ -z "$BIN" ] && { echo "$SOLC_OUT"; die "solc failed on $yf"; }
    echo "  $yf: $(( ${#BIN} / 2 )) bytes"
    eval "${yf}_BIN=\$BIN"
done
ok "Yul compiled"

# ── Step 5: Start geth ───────────────────────────────────────────
echo ""
echo -e "${B}── Step 5 : Start geth ──${N}"
GETH_DATA_DIR="$(mktemp -d /tmp/nvmpy-cmp-XXXXXX)"
"$GETH_BIN" --dev --dev.period=0 --dev.gaslimit 500000000 --rpc.gascap 0 \
    --http --http.port="$GETH_PORT" --http.api="eth,net,web3,personal" \
    --datadir="$GETH_DATA_DIR" --verbosity=1 2>"$GETH_DATA_DIR/geth.log" &
GETH_PID=$!
RPC="http://127.0.0.1:$GETH_PORT"
for i in $(seq 1 30); do cast block-number --rpc-url "$RPC" &>/dev/null 2>&1 && break; sleep 0.5; done
ACCOUNT=$(cast rpc --rpc-url "$RPC" eth_accounts | jq -r '.[0]')
ok "geth ready"

# ── Step 6: Deploy ────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 6 : Deploy ──${N}"
cd "$SOLIDITY_DIR"
rm -f src/FalconNTT_Fwd_Opcode.sol  # safety: no stale verbatim files
forge build --force 2>&1 | tail -3
ok "forge build (precompile)"

deploy_forge() {
    local bc=$(forge inspect "$1" bytecode 2>/dev/null | tr -d '[:space:]')
    [ -n "$bc" ] || { echo ""; return 1; }
    local out
    for _a in 1 2 3; do
        out=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --create "$bc" --json 2>&1) && break; sleep 2
    done
    echo "$out" | python3 -c "import sys,json;d=json.load(sys.stdin);print(d.get('contractAddress',''))" 2>/dev/null | tr -d '[:space:]'
}

deploy_raw() {
    local out
    for _a in 1 2 3; do
        out=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --create "0x$1" --json 2>&1) && break; sleep 2
    done
    echo "$out" | python3 -c "import sys,json;d=json.load(sys.stdin);print(d.get('contractAddress',''))" 2>/dev/null | tr -d '[:space:]'
}

PACKED=$(deploy_forge FalconNTT_Packed) && ok "FalconNTT_Packed   → $PACKED" || die "deploy Packed"
YUL=$(deploy_forge FalconNTT_Yul 2>/dev/null) && ok "FalconNTT_Yul      → $YUL" || YUL=""
OPC_FWD=$(deploy_raw "$FalconNTT_Fwd_Opcode_BIN") && ok "Opcode Fwd         → $OPC_FWD" || die "deploy Opcode Fwd"
OPC_INV=$(deploy_raw "$FalconNTT_Inv_Opcode_BIN") && ok "Opcode Inv         → $OPC_INV" || die "deploy Opcode Inv"
sleep 1

# ── Step 7: Precompile tests ─────────────────────────────────────
echo ""
echo -e "${B}── Step 7 : Precompile NTT tests ──${N}"
run_test() {
    local r=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$1" "${2}()" 2>&1) || true
    if echo "$r" | grep -qi "revert\|error"; then fail "$3" "$(echo "$r" | head -1 | cut -c1-80)"
    else ok "$3"; fi
}
run_test "$PACKED" "testRoundtrip"   "Roundtrip (precompile)"
run_test "$PACKED" "testZero"        "Zero (precompile)"
run_test "$PACKED" "testLinearity"   "Linearity (precompile)"
run_test "$PACKED" "testConvolution" "Convolution (precompile)"

# ── Step 8: Cross-check precompile vs opcode ──────────────────────
echo ""
echo -e "${B}── Step 8 : Cross-check Precompile vs Opcode ──${N}"

crosscheck() {
    local label="$1" pre_addr="$2" pre_sig="$3" opc_addr="$4" opc_sel="$5"
    local h_pre h_opc
    h_pre=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$pre_addr" "$pre_sig" 2>&1 || echo "ERROR")
    h_opc=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$opc_addr" "$opc_sel" 2>&1 || echo "ERROR")

    if echo "$h_pre" | grep -qi "error\|revert"; then
        fail "$label: precompile hash failed" "$(echo "$h_pre" | head -1)"
    elif echo "$h_opc" | grep -qi "error\|revert\|crash"; then
        fail "$label: opcode hash failed" "$(echo "$h_opc" | head -1)"
    else
        local hp=$(echo "$h_pre" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')
        local ho=$(echo "$h_opc" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')
        if [ "$hp" = "$ho" ]; then
            ok "$label: Precompile == Opcode"
        else
            fail "$label: HASH MISMATCH"
            echo "    Precompile: $hp"
            echo "    Opcode:     $ho"
        fi
    fi
}

# Forward: both use same ABI
crosscheck "Forward NTT" "$PACKED" "nttForwardHash()(bytes32)" "$OPC_FWD" "nttForwardHash()(bytes32)"

# Inverse: both use same ABI
crosscheck "Inverse NTT" "$PACKED" "nttInverseHash()(bytes32)" "$OPC_INV" "nttInverseHash()(bytes32)"

# ── Step 8b: Python reference cross-check ─────────────────────────
echo ""
echo -e "${B}── Step 8b : Python Reference Cross-Check ──${N}"
if command -v python3 &>/dev/null && python3 -c "from Crypto.Hash import keccak" 2>/dev/null; then
    PY_FWD=$(cd "$SCRIPT_DIR" && python3 ntt_reference.py --forward-hash 2>/dev/null || echo "")
    if [ -n "$PY_FWD" ]; then
        SOL_FWD=$(cast call --rpc-url "$RPC" --from "$ACCOUNT" "$PACKED" "nttForwardHash()(bytes32)" 2>/dev/null || echo "FAILED")

        if [ "$PY_FWD" = "$SOL_FWD" ]; then
            ok "Forward: Python == Solidity ($PY_FWD)"
        else
            fail "Forward: Python=$PY_FWD Solidity=$SOL_FWD"
        fi

        PY_INV=$(cd "$SCRIPT_DIR" && python3 -c "
from ntt_reference import test_poly, ntt_inverse, pack_be, hash_ntt
print('0x' + hash_ntt(ntt_inverse(test_poly())))
" 2>/dev/null || echo "")
        SOL_INV=$(cast call --rpc-url "$RPC" --from "$ACCOUNT" "$PACKED" "nttInverseHash()(bytes32)" 2>/dev/null || echo "FAILED")
        if [ -n "$PY_INV" ]; then
    
            if [ "$PY_INV" = "$SOL_INV" ]; then
                ok "Inverse: Python == Solidity ($PY_INV)"
            else
                fail "Inverse: Python=$PY_INV Solidity=$SOL_INV"
            fi
        fi
    else
        echo "  SKIP (Python NTT failed)"
    fi
else
    echo "  SKIP (pycryptodome not installed: pip install pycryptodome)"
fi

# ── Step 9: Gas comparison ────────────────────────────────────────
echo ""
echo -e "${B}── Step 9 : Gas comparison ──${N}"
echo ""

bench() {
    [ -z "$1" ] && { echo ""; return; }
    local raw=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$1" "${2}" 2>&1 || true)
    python3 -c "v='${raw}'.split()[0].strip();print(int(v,16) if v.startswith('0x') else int(v))" 2>/dev/null || echo ""
}

G_PRE_FWD=$(bench "$PACKED" "gasNttForward()(uint256)")
G_PRE_INV=$(bench "$PACKED" "gasNttInverse()(uint256)")
G_OPC_FWD=$(bench "$OPC_FWD" "gasNttForward()(uint256)")
G_OPC_INV=$(bench "$OPC_INV" "gasNttInverse()(uint256)")
G_YUL_FWD=""; G_YUL_INV=""
[ -n "$YUL" ] && G_YUL_FWD=$(bench "$YUL" "gasNttFwdYul()(uint256)") && G_YUL_INV=$(bench "$YUL" "gasNttInvYul()(uint256)")

printf "  ${B}%-18s %12s %12s %12s${N}\n" "" "Pure Yul" "Precompile" "Opcode"
printf "  %-18s %12s %12s %12s\n" "NTT forward" "${G_YUL_FWD:-n/a}" "${G_PRE_FWD:-err}" "${G_OPC_FWD:-err}"
printf "  %-18s %12s %12s %12s\n" "NTT inverse" "${G_YUL_INV:-n/a}" "${G_PRE_INV:-err}" "${G_OPC_INV:-err}"

if [ -n "$G_PRE_FWD" ] && [ -n "$G_OPC_FWD" ] && [ "$G_OPC_FWD" -gt 0 ] 2>/dev/null; then
    DIFF_F=$((G_PRE_FWD - G_OPC_FWD))
    echo ""
    echo -e "  ${G}Forward savings: ${DIFF_F} gas (precompile → opcode)${N}"
fi
if [ -n "$G_PRE_INV" ] && [ -n "$G_OPC_INV" ] && [ "$G_OPC_INV" -gt 0 ] 2>/dev/null; then
    DIFF_I=$((G_PRE_INV - G_OPC_INV))
    echo -e "  ${G}Inverse savings: ${DIFF_I} gas (precompile → opcode)${N}"
fi

echo ""
echo -e "${B}  Results: $PASS passed, $FAIL failed${N}"
echo ""
[ "$FAIL" -gt 0 ] && exit 1 || true
