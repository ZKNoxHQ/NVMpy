#!/usr/bin/env bash
# =============================================================================
# test_opcode.sh — Build geth with VECOP opcode (0x4c), compile Yul NTT, bench
# Usage:  ./test_opcode.sh [GETH_DIR]
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GETH_DIR="${1:-$HOME/go-ethereum}"
VMDIR="$GETH_DIR/core/vm"
GETH_PORT=8563
GETH_PID=""
GETH_DATA_DIR=""

G='\033[0;32m'; R='\033[0;31m'; C='\033[0;36m'; B='\033[1m'; N='\033[0m'
ok()   { echo -e "  ${G}PASS${N}  $*"; }
fail() { echo -e "  ${R}FAIL${N}  $*"; }
info() { echo -e "  ${C}  ..${N}  $*"; }
die()  { echo -e "  ${R} ERR${N}  $*"; exit 1; }

cleanup() {
    [ -n "$GETH_PID" ] && kill "$GETH_PID" 2>/dev/null; wait "$GETH_PID" 2>/dev/null || true
    [ -n "$GETH_DATA_DIR" ] && rm -rf "$GETH_DATA_DIR" 2>/dev/null || true
}
trap cleanup EXIT

[ -f "$VMDIR/evm.go" ] || die "Not a geth tree: $GETH_DIR"
for t in cast jq python3 solc; do command -v "$t" &>/dev/null || die "Missing: $t"; done

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${N}"
echo -e "${B}  NVMpy — Opcode (0x4c) NTT Test${N}"
echo -e "${B}═══════════════════════════════════════════════════════${N}"

# ── Integrate opcode ─────────────────────────────────────────────
echo ""
echo -e "${B}── Step 1 : Integrate opcode (0x4c) ──${N}"
if [ -f "$SCRIPT_DIR/opcode/integrate_vecop.sh" ]; then
    bash "$SCRIPT_DIR/opcode/integrate_vecop.sh" "$GETH_DIR" 2>&1 | tail -5
    info "Base integration done"
fi
# Install patched handler (WHERE + byte-swap)
cp "$SCRIPT_DIR/precompile/instructions_vecop.go" "$VMDIR/"
# Ensure single C kernel (no duplicates)
rm -f "$VMDIR/precompile_fast.c" "$VMDIR/precompile_fast.h"
[ -f "$VMDIR/vecop_avx2.c" ] || cp "$SCRIPT_DIR/precompile/precompile_fast.c" "$VMDIR/vecop_avx2.c"
[ -f "$VMDIR/vecop_avx2.h" ] || cp "$SCRIPT_DIR/precompile/precompile_fast.h" "$VMDIR/vecop_avx2.h"
ok "Opcode integrated"

# ── Build geth ───────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 2 : Build geth (CGO_ENABLED=1) ──${N}"
cd "$GETH_DIR" && CGO_ENABLED=1 make geth 2>&1 | tail -3
GETH_BIN="$GETH_DIR/build/bin/geth"
[ -x "$GETH_BIN" ] || die "geth not built"
ok "geth built"

# ── Compile Yul ──────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 3 : Compile Yul ──${N}"
YUL_FILE="$SCRIPT_DIR/solidity2/src/FalconNTT_Fwd_Opcode.yul"
[ -f "$YUL_FILE" ] || die "Missing $YUL_FILE"
SOLC_OUT=$(solc --strict-assembly --optimize "$YUL_FILE" 2>&1)
BIN=$(echo "$SOLC_OUT" | sed -n '/Binary representation:/,/^$/{ /Binary/d; /^$/d; p; }' | tr -d '[:space:]')
if [ -z "$BIN" ]; then echo "$SOLC_OUT"; die "solc failed"; fi
echo "  Bytecode: $(( ${#BIN} / 2 )) bytes"
ok "Yul compiled"

# ── Start geth ───────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 4 : Start geth ──${N}"
GETH_DATA_DIR="$(mktemp -d /tmp/nvmpy-opc-XXXXXX)"
"$GETH_BIN" --dev --dev.period=0 --dev.gaslimit 500000000 --rpc.gascap 0 \
    --http --http.port="$GETH_PORT" --http.api="eth,net,web3,personal" \
    --datadir="$GETH_DATA_DIR" --verbosity=1 2>"$GETH_DATA_DIR/geth.log" &
GETH_PID=$!
RPC="http://127.0.0.1:$GETH_PORT"
for i in $(seq 1 30); do cast block-number --rpc-url "$RPC" &>/dev/null 2>&1 && break; sleep 0.5; done
ACCOUNT=$(cast rpc --rpc-url "$RPC" eth_accounts | jq -r '.[0]')
# Wait for transaction indexing to complete
for i in $(seq 1 10); do
    cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --to "$ACCOUNT" --value 0 --json &>/dev/null && break
    sleep 1
done
ok "geth ready"

# ── Deploy ────────────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 5 : Deploy ──${N}"
set +e
DEPLOY=""
DEPLOY_RC=1
for _attempt in 1 2 3 4 5; do
    DEPLOY=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --create "0x$BIN" --json 2>&1)
    DEPLOY_RC=$?
    [ $DEPLOY_RC -eq 0 ] && break
    sleep 2
done
set -e
ADDR=""
if [ $DEPLOY_RC -eq 0 ]; then
    ADDR=$(echo "$DEPLOY" | python3 -c "
import sys,json
try:
    d=json.load(sys.stdin)
    print(d.get('contractAddress',''))
except:
    print('')
" 2>/dev/null | tr -d '[:space:]')
fi
if [ -z "$ADDR" ]; then
    echo "  cast exit code: $DEPLOY_RC"
    echo "  cast output:"
    echo "$DEPLOY" | head -10
    die "Deploy failed"
fi
ok "Deployed → $ADDR"
sleep 1

# ── Benchmark ────────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 6 : Benchmark ──${N}"
RAW=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$ADDR" "0x7a1a4e46" 2>&1 || true)
if echo "$RAW" | grep -qi "error\|revert\|crash"; then
    fail "gasNttForward() failed"
    echo "  $RAW" | head -5
else
    GAS=$(python3 -c "v='${RAW}'.strip();print(int(v,16) if v.startswith('0x') else int(v))" 2>/dev/null || echo "?")
    echo ""
    echo -e "  ${G}NTT Forward (opcode 0x4c): ${GAS} gas${N}"
fi

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${N}"
