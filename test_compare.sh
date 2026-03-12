#!/usr/bin/env bash
# =============================================================================
# test_compare.sh — Build geth with precompile+opcode, compare NTT gas
# Usage:  ./test_compare.sh [GETH_DIR]
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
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
cp "$SCRIPT_DIR/precompile/contracts_vecop.go"    "$VMDIR/"
cp "$SCRIPT_DIR/precompile/contracts_vecop_run.go" "$VMDIR/"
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
cp "$SCRIPT_DIR/precompile/instructions_vecop.go" "$VMDIR/"
rm -f "$VMDIR/precompile_fast.c" "$VMDIR/precompile_fast.h"
[ -f "$VMDIR/vecop_avx2.c" ] || cp "$SCRIPT_DIR/precompile/precompile_fast.c" "$VMDIR/vecop_avx2.c"
[ -f "$VMDIR/vecop_avx2.h" ] || cp "$SCRIPT_DIR/precompile/precompile_fast.h" "$VMDIR/vecop_avx2.h"
ok "Opcode ready"

# ── Step 3: Build geth ───────────────────────────────────────────
echo ""
echo -e "${B}── Step 3 : Build geth (CGO_ENABLED=1) ──${N}"
cd "$GETH_DIR" && CGO_ENABLED=1 make geth 2>&1 | tail -3
GETH_BIN="$GETH_DIR/build/bin/geth"
[ -x "$GETH_BIN" ] || die "geth not built"
ok "geth built"

# ── Step 4: Compile Yul (opcode NTT) ────────────────────────────
echo ""
echo -e "${B}── Step 4 : Compile Yul NTT ──${N}"
YUL_FILE="$SCRIPT_DIR/solidity2/src/FalconNTT_Fwd_Opcode.yul"
[ -f "$YUL_FILE" ] || die "Missing $YUL_FILE"
SOLC_OUT=$(solc --strict-assembly --optimize "$YUL_FILE" 2>&1)
OPC_BIN=$(echo "$SOLC_OUT" | sed -n '/Binary representation:/,/^$/{ /Binary/d; /^$/d; p; }' | tr -d '[:space:]')
[ -z "$OPC_BIN" ] && { echo "$SOLC_OUT"; die "solc failed"; }
echo "  Opcode NTT bytecode: $(( ${#OPC_BIN} / 2 )) bytes"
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
OPCODE=$(deploy_raw "$OPC_BIN") && ok "FalconNTT_Opcode   → $OPCODE" || die "deploy Opcode"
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

# Both compute NTT of same test poly: a[i] = (i*37+5) % 12289
# Compare keccak256 of packed output
HASH_PRE=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" \
    "$PACKED" "nttForwardHash()(bytes32)" 2>&1 || echo "ERROR")
HASH_OPC=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" \
    "$OPCODE" "0xaabbccdd" 2>&1 || echo "ERROR")

if echo "$HASH_PRE" | grep -qi "error\|revert"; then
    fail "Precompile nttForwardHash() failed" "$HASH_PRE"
elif echo "$HASH_OPC" | grep -qi "error\|revert\|crash"; then
    fail "Opcode nttForwardHash() failed" "$HASH_OPC"
else
    # Normalize: strip whitespace, lowercase
    H_PRE=$(echo "$HASH_PRE" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')
    H_OPC=$(echo "$HASH_OPC" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')
    if [ "$H_PRE" = "$H_OPC" ]; then
        ok "NTT output hash: Precompile == Opcode ($H_PRE)"
    else
        fail "NTT output hash MISMATCH"
        echo "    Precompile: $H_PRE"
        echo "    Opcode:     $H_OPC"
    fi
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
G_OPC_FWD=$(bench "$OPCODE" "0x7a1a4e46")
G_YUL_FWD=""; G_YUL_INV=""
[ -n "$YUL" ] && G_YUL_FWD=$(bench "$YUL" "gasNttFwdYul()(uint256)") && G_YUL_INV=$(bench "$YUL" "gasNttInvYul()(uint256)")

printf "  ${B}%-18s %12s %12s %12s${N}\n" "" "Pure Yul" "Precompile" "Opcode"
printf "  %-18s %12s %12s %12s\n" "NTT forward" "${G_YUL_FWD:-n/a}" "${G_PRE_FWD:-err}" "${G_OPC_FWD:-err}"
printf "  %-18s %12s %12s %12s\n" "NTT inverse" "${G_YUL_INV:-n/a}" "${G_PRE_INV:-err}" "n/a"

if [ -n "$G_PRE_FWD" ] && [ -n "$G_OPC_FWD" ] && [ "$G_OPC_FWD" -gt 0 ] 2>/dev/null; then
    DIFF=$((G_PRE_FWD - G_OPC_FWD))
    echo ""
    echo -e "  ${G}Precompile → Opcode savings: ${DIFF} gas${N}"
fi

echo ""
echo -e "${B}  Results: $PASS passed, $FAIL failed${N}"
echo ""
[ "$FAIL" -gt 0 ] && exit 1 || true
