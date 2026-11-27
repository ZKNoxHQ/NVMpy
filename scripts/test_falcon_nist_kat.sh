#!/usr/bin/env bash
# =============================================================================
# test_falcon_nist_kat.sh — Run ZKNOX_falcon_NVMpy against the full NIST
# KAT file (falcon512-KAT.rsp, 100 vectors).
#
# Approach: deploy a Solidity wrapper (ZKNOX_falcon_NVMpy_KATWrapper) that
# accepts (pk, sm, mlen) and does the full NIST decoding internally
# (decompress_KAT + NTT + verify). The shell harness only parses the .rsp
# file to extract the raw fields.
#
# Usage:  ./test_falcon_nist_kat.sh [GETH_DIR] [MAX_VECTORS]
# Example: ./test_falcon_nist_kat.sh ~/go-ethereum 100
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GETH_DIR="${1:-$HOME/go-ethereum}"
MAX_VECTORS="${2:-100}"
SOLIDITY_DIR="$SCRIPT_DIR/solidity"
KAT_RSP="$SCRIPT_DIR/kat/falcon512-KAT.rsp"
GETH_PORT=8567
GETH_PID=""
GETH_DATA_DIR=""
PASS=0; FAIL=0

G='\033[0;32m'; R='\033[0;31m'; C='\033[0;36m'; B='\033[1m'; N='\033[0m'
ok()   { echo -e "  ${G}PASS${N}  $1"; PASS=$((PASS+1)); }
fail() { echo -e "  ${R}FAIL${N}  $1"; [ -n "${2:-}" ] && echo "        $2"; FAIL=$((FAIL+1)); }
info() { echo -e "  ${C}  ..${N}  $1"; }
die()  { echo -e "  ${R} ERR${N}  $*"; exit 1; }

cleanup() {
    [ -n "$GETH_PID" ] && kill "$GETH_PID" 2>/dev/null && wait "$GETH_PID" 2>/dev/null || true
    [ -n "$GETH_DATA_DIR" ] && rm -rf "$GETH_DATA_DIR" 2>/dev/null || true
}
trap cleanup EXIT

VMDIR="$GETH_DIR/core/vm"
[ -f "$VMDIR/evm.go" ] || die "Not a geth tree: $GETH_DIR"
[ -f "$KAT_RSP" ] || die "Missing $KAT_RSP — copy from falcon repo"

for t in forge cast jq python3; do command -v "$t" &>/dev/null || die "Missing: $t"; done

source "$SCRIPT_DIR/nvmpy_env.sh" 2>/dev/null || true

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${N}"
echo -e "${B}  ZKNOX_falcon_NVMpy — NIST KAT validation${N}"
echo -e "${B}  Target: $MAX_VECTORS vectors from falcon512-KAT.rsp${N}"
echo -e "${B}═══════════════════════════════════════════════════════${N}"

# ── Step 1 : Sanity check on geth state ─────────────────────────
echo ""
echo -e "${B}── Step 1 : Verify precompiles installed ──${N}"

if ! grep -q "vecOpPrecompile" "$VMDIR/contracts.go" 2>/dev/null; then
    die "VECOP precompile (0x20) not installed. Run test_ethfalcon_nvmpy.sh first."
fi
info "VECOP (0x20) installed"

if ! grep -q "shakePrecompile" "$VMDIR/contracts.go" 2>/dev/null; then
    die "SHAKE precompile (0x21) not installed. Run test_falcon_nvmpy.sh first."
fi
info "SHAKE (0x21) installed"
ok "Precompiles ready"

# Build geth if not done
GETH_BIN="$GETH_DIR/build/bin/geth"
if [ ! -x "$GETH_BIN" ]; then
    info "Building geth..."
    cd "$GETH_DIR" && CGO_ENABLED=1 go build -tags "${VECOP_GO_TAGS:-}" -o build/bin/geth ./cmd/geth 2>&1 | tail -3
    [ -x "$GETH_BIN" ] || die "geth not built"
fi

# ── Step 2 : Start geth ─────────────────────────────────────────
echo ""
echo -e "${B}── Step 2 : Start geth ──${N}"
GETH_DATA_DIR="$(mktemp -d /tmp/falcon-kat-XXXXXX)"
"$GETH_BIN" --dev --dev.period=0 --dev.gaslimit 9999999999 --rpc.gascap 9999999999 \
    --http --http.port="$GETH_PORT" --http.api="eth,net,web3" \
    --datadir="$GETH_DATA_DIR" --verbosity=1 2>"$GETH_DATA_DIR/geth.log" &
GETH_PID=$!
RPC="http://127.0.0.1:$GETH_PORT"
for i in $(seq 1 60); do cast block-number --rpc-url "$RPC" &>/dev/null && break; sleep 0.5; done
sleep 3
ACCOUNT=$(cast rpc --rpc-url "$RPC" eth_accounts | jq -r '.[0]')
ok "geth ready on $RPC"

# ── Step 3 : Build with forge ──────────────────────────────────
echo ""
echo -e "${B}── Step 3 : Build with forge ──${N}"
cd "$SOLIDITY_DIR"
forge build 2>&1 | tail -3
ok "forge build"

# ── Step 4 : Deploy ────────────────────────────────────────────
echo ""
echo -e "${B}── Step 4 : Deploy contracts ──${N}"

deploy_no_args() {
    local contract="$1"
    local bc=$(forge inspect "$contract" bytecode 2>/dev/null | tr -d '[:space:]')
    [ -n "$bc" ] || { echo ""; return 1; }
    for _a in 1 2 3 4 5 6 7 8; do
        out=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked \
            --gas-limit 10000000 --create "$bc" --json 2>&1) && break
        sleep 3
    done
    echo "$out" | python3 -c "import sys,json;d=json.load(sys.stdin);print(d.get('contractAddress',''))" 2>/dev/null | tr -d '[:space:]'
}

deploy_with_addr() {
    local contract="$1"
    local arg_addr="$2"
    local bc=$(forge inspect "$contract" bytecode 2>/dev/null | tr -d '[:space:]')
    [ -n "$bc" ] || { echo ""; return 1; }
    local addr_padded=$(printf "%064s" "${arg_addr#0x}" | tr ' ' '0')
    for _a in 1 2 3 4 5 6 7 8; do
        out=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked \
            --gas-limit 10000000 --create "${bc}${addr_padded}" --json 2>&1) && break
        sleep 3
    done
    echo "$out" | python3 -c "import sys,json;d=json.load(sys.stdin);print(d.get('contractAddress',''))" 2>/dev/null | tr -d '[:space:]'
}

FALCON_ADDR=$(deploy_no_args ZKNOX_falcon_NVMpy)
[ -n "$FALCON_ADDR" ] || die "ZKNOX_falcon_NVMpy deploy failed"
ok "ZKNOX_falcon_NVMpy → $FALCON_ADDR"

WRAPPER_ADDR=$(deploy_with_addr ZKNOX_falcon_NVMpy_KATWrapper "$FALCON_ADDR")
[ -n "$WRAPPER_ADDR" ] || die "KATWrapper deploy failed"
ok "ZKNOX_falcon_NVMpy_KATWrapper → $WRAPPER_ADDR"
sleep 1

# ── Step 5 : Parse KAT file ─────────────────────────────────────
echo ""
echo -e "${B}── Step 5 : Parse $KAT_RSP ──${N}"

KAT_DATA_FILE="$GETH_DATA_DIR/kat_data.tsv"
python3 << PYEOF > "$KAT_DATA_FILE"
"""Parse falcon512-KAT.rsp and emit one TSV line per vector:
  count<TAB>mlen<TAB>pk_hex<TAB>sm_hex
"""
import re, sys
src = open("$KAT_RSP").read()

# Each block: count = N\nseed = ...\nmlen = M\nmsg = ...\npk = ...\nsk = ...\nsmlen = S\nsm = ...
blocks = re.split(r'\n\s*\n', src)
n = 0
for blk in blocks:
    m_count = re.search(r'count\s*=\s*(\d+)', blk)
    m_mlen  = re.search(r'mlen\s*=\s*(\d+)', blk)
    m_pk    = re.search(r'pk\s*=\s*([0-9A-Fa-f]+)', blk)
    m_sm    = re.search(r'sm\s*=\s*([0-9A-Fa-f]+)', blk)
    if not (m_count and m_mlen and m_pk and m_sm):
        continue
    print(f"{m_count.group(1)}\t{m_mlen.group(1)}\t{m_pk.group(1).lower()}\t{m_sm.group(1).lower()}")
    n += 1
print(f"# parsed {n} vectors", file=sys.stderr)
PYEOF

TOTAL=$(wc -l < "$KAT_DATA_FILE")
info "Parsed $TOTAL vectors from KAT file"

# ── Step 6 : Verify each vector ─────────────────────────────────
echo ""
echo -e "${B}── Step 6 : Verifying $MAX_VECTORS NIST KAT vectors ──${N}"

i=0
TOTAL_GAS=0
GAS_COUNT=0
KAT_PASS=0
KAT_FAIL=0
START_TIME=$(date +%s%N)

while IFS=$'\t' read -r count mlen pk_hex sm_hex; do
    [ "$i" -ge "$MAX_VECTORS" ] && break
    i=$((i+1))

    CALL=$(cast calldata "verifyKAT(bytes,bytes,uint256)" "0x${pk_hex}" "0x${sm_hex}" "$mlen" 2>/dev/null)
    RESULT=$(timeout 90 cast call --rpc-url "$RPC" --from "$ACCOUNT" \
        "$WRAPPER_ADDR" "$CALL" 2>&1 || echo "ERROR")

    if [[ "$RESULT" == *"0000000000000000000000000000000000000000000000000000000000000001" ]]; then
        # Quick gas estimate (only every 10 vectors to save time)
        if [ $((i % 10)) -eq 1 ] || [ "$i" -le 5 ]; then
            GAS=$(cast estimate --rpc-url "$RPC" --from "$ACCOUNT" "$WRAPPER_ADDR" "$CALL" 2>/dev/null || echo 0)
            if [ "$GAS" -gt 0 ] 2>/dev/null; then
                TOTAL_GAS=$((TOTAL_GAS + GAS))
                GAS_COUNT=$((GAS_COUNT + 1))
                printf "  ${G}PASS${N} kat[%3d] (mlen=%3d) gas=%'d\n" "$count" "$mlen" "$GAS"
            else
                printf "  ${G}PASS${N} kat[%3d] (mlen=%3d)\n" "$count" "$mlen"
            fi
        else
            # Compact: only show every 10th
            [ $((i % 10)) -eq 0 ] && printf "  ${G}PASS${N} kat[%3d..%3d] (10 vectors)\n" "$((count - 9))" "$count"
        fi
        KAT_PASS=$((KAT_PASS + 1))
    else
        printf "  ${R}FAIL${N} kat[%3d] (mlen=%3d) result=%s\n" "$count" "$mlen" "$(echo $RESULT | head -c 80)"
        KAT_FAIL=$((KAT_FAIL + 1))
    fi
done < "$KAT_DATA_FILE"

ELAPSED_NS=$(($(date +%s%N) - START_TIME))
ELAPSED_S=$(awk -v ns="$ELAPSED_NS" 'BEGIN { printf "%.2f", ns/1e9 }')

# ── Step 7 : Summary ────────────────────────────────────────────
echo ""
echo -e "${B}── Step 7 : Summary ──${N}"
echo ""
printf "  ${B}Vectors tested:    %d${N}\n" "$i"
printf "  ${B}PASSED:            %d${N}\n" "$KAT_PASS"
printf "  ${B}FAILED:            %d${N}\n" "$KAT_FAIL"
printf "  ${B}Elapsed:           %ss${N}\n" "$ELAPSED_S"
if [ "$GAS_COUNT" -gt 0 ]; then
    AVG_GAS=$((TOTAL_GAS / GAS_COUNT))
    printf "  ${B}Avg gas/verify:    %'d gas (over %d sampled)${N}\n" "$AVG_GAS" "$GAS_COUNT"
    printf "  ${B}                   (incl. decompression + NTT inside wrapper)${N}\n"
fi

echo ""
if [ "$KAT_FAIL" -eq 0 ] && [ "$KAT_PASS" -ge "$MAX_VECTORS" ]; then
    echo -e "  ${G}${B}🎯 NIST Falcon round-3 compliance: ALL ${KAT_PASS}/${i} vectors validated${N}"
    exit 0
else
    echo -e "  ${R}${B}❌ Some vectors failed (${KAT_FAIL} failed out of ${i})${N}"
    exit 1
fi
