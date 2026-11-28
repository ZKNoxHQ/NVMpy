#!/usr/bin/env bash
# =============================================================================
# test_opcode.sh — Build geth with VECOP opcode (0x4c), compile Yul NTT, bench
# Usage:  ./test_opcode.sh [GETH_DIR]
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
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
bash "$SCRIPT_DIR/scripts/gen_default_gas.sh"
(cd "$GETH_DIR" && git checkout core/vm/gas_table.go 2>/dev/null) || true
cp "$SCRIPT_DIR/opcode/instructions_vecop.go" "$VMDIR/"
cp "$SCRIPT_DIR/precompile/vecop_gas_table.go"           "$VMDIR/"
cp "$SCRIPT_DIR/opcode/instructions_vecop_test.go"       "$VMDIR/"
ok "Opcode integrated (VECOP core installed by integrate_vecop.sh)"
source "$SCRIPT_DIR/nvmpy_env.sh"
(cd "$GETH_DIR" && CGO_ENABLED=1 go test -count=1 -tags "$VECOP_GO_TAGS" -run 'TestOpVecop|TestVecOpExec' ./core/vm/ | tail -1)

# ── Build geth ───────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 2 : Build geth (CGO_ENABLED=1) ──${N}"
cd "$GETH_DIR" && CGO_ENABLED=1 go build -tags "$VECOP_GO_TAGS" -o build/bin/geth ./cmd/geth 2>&1 | tail -3
GETH_BIN="$GETH_DIR/build/bin/geth"
[ -x "$GETH_BIN" ] || die "geth not built"
ok "geth built"

# ── Compile Yul ──────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 3 : Compile Yul ──${N}"
declare -A YUL_BINS
for yf in FalconNTT_Fwd_Opcode FalconNTT_Inv_Opcode; do
    YUL_FILE="$SCRIPT_DIR/opcode/solidity/${yf}.yul"
    [ -f "$YUL_FILE" ] || die "Missing $YUL_FILE"
    SOLC_OUT=$(solc --strict-assembly --optimize --evm-version cancun "$YUL_FILE" 2>&1)
    BIN=$(echo "$SOLC_OUT" | sed -n '/Binary representation:/,/^$/{ /Binary/d; /^$/d; p; }' | tr -d '[:space:]')
    if [ -z "$BIN" ]; then echo "$SOLC_OUT"; die "solc failed on $yf"; fi
    echo "  $yf: $(( ${#BIN} / 2 )) bytes"
    eval "${yf}_BIN=\$BIN"
done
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

deploy_yul() {
    local bin="$1"
    set +e
    local out=""
    local rc=1
    for _a in 1 2 3 4 5; do
        out=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --create "0x$bin" --json 2>&1)
        rc=$?
        [ $rc -eq 0 ] && break; sleep 2
    done
    set -e
    echo "$out" | python3 -c "import sys,json;d=json.load(sys.stdin);print(d.get('contractAddress',''))" 2>/dev/null | tr -d '[:space:]'
}

ADDR_FWD=$(deploy_yul "$FalconNTT_Fwd_Opcode_BIN")
[ -z "$ADDR_FWD" ] && die "Deploy Fwd failed"
ok "Fwd → $ADDR_FWD"

ADDR_INV=$(deploy_yul "$FalconNTT_Inv_Opcode_BIN")
[ -z "$ADDR_INV" ] && die "Deploy Inv failed"
ok "Inv → $ADDR_INV"
sleep 1

# ── Benchmark ────────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 6 : Benchmark ──${N}"

bench_opc() {
    local raw=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$1" "$2" 2>&1 || true)
    if echo "$raw" | grep -qi "error\|revert\|crash"; then
        echo "err"
        echo "  $raw" | head -3 >&2
    else
        python3 -c "v='${raw}'.strip();print(int(v,16) if v.startswith('0x') else int(v))" 2>/dev/null || echo "?"
    fi
}

G_FWD=$(bench_opc "$ADDR_FWD" "gasNttForward()(uint256)")
G_INV=$(bench_opc "$ADDR_INV" "gasNttInverse()(uint256)")

echo ""
printf "  %-18s %12s\n" "NTT forward" "${G_FWD}"
printf "  %-18s %12s\n" "NTT inverse" "${G_INV}"

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${N}"
