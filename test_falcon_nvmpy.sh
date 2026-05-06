#!/usr/bin/env bash
# =============================================================================
# test_falcon_nvmpy.sh — Validate + bench ZKNOX_falcon_NVMpy (NIST-compliant).
#
# Same shape as test_ethfalcon_nvmpy.sh but for the NIST variant: uses both
# the VECOP precompile (0x20) AND the SHAKE-256 precompile (0x21).
#
# Usage: ./test_falcon_nvmpy.sh [GETH_DIR]
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GETH_DIR="${1:-$HOME/go-ethereum}"
VMDIR="$GETH_DIR/core/vm"
SOLIDITY_DIR="$SCRIPT_DIR/solidity"
SHAKE_DIR="$SCRIPT_DIR/SHAKE"
PRECOMPILE_DIR="$SCRIPT_DIR/precompile"
VECTORS_JSON="$SCRIPT_DIR/falcon_port/test_vectors_nist_falcon.json"
GETH_PORT=8566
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

[ -f "$VMDIR/evm.go" ] || die "Not a geth tree: $GETH_DIR"
[ -f "$VECTORS_JSON" ] || die "Missing $VECTORS_JSON"
[ -d "$PRECOMPILE_DIR" ] || die "Missing $PRECOMPILE_DIR"
[ -d "$SHAKE_DIR" ] || die "Missing $SHAKE_DIR"
for t in forge cast jq python3; do command -v "$t" &>/dev/null || die "Missing: $t"; done

source "$SCRIPT_DIR/nvmpy_env.sh" 2>/dev/null || true

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${N}"
echo -e "${B}  ZKNOX_falcon_NVMpy (NIST) — verify + bench${N}"
echo -e "${B}═══════════════════════════════════════════════════════${N}"

# ── Step 1 : Integrate precompiles (0x20 + 0x21) ───────────────
echo ""
echo -e "${B}── Step 1 : Integrate precompiles (0x20 VECOP + 0x21 SHAKE) ──${N}"

# VECOP precompile (0x20) is assumed to be ALREADY installed in geth from
# a previous run of test_ethfalcon_nvmpy.sh. Touching its files now would
# overwrite renames/patches that ethfalcon has applied. We only need to
# add the SHAKE-256 precompile (0x21).
#
# Sanity-check that VECOP is present:
if ! grep -q "vecOpPrecompile" "$VMDIR/contracts.go" 2>/dev/null; then
    die "VECOP precompile (0x20) not installed. Run test_ethfalcon_nvmpy.sh first."
fi
info "VECOP (0x20) already installed (by test_ethfalcon_nvmpy.sh)"

# Copy SHAKE precompile files
cp "$SHAKE_DIR/contracts_shake.go"      "$VMDIR/" 2>/dev/null
cp "$SHAKE_DIR/contracts_shake_test.go" "$VMDIR/" 2>/dev/null || true

# Register SHAKE precompile (0x21) if not already registered
CONTRACTS="$VMDIR/contracts.go"
if ! grep -q "shakePrecompile" "$CONTRACTS"; then
    for MAP in PrecompiledContractsOsaka PrecompiledContractsPrague PrecompiledContractsCancun; do
        AL=$(grep -n "$MAP = PrecompiledContracts{" "$CONTRACTS" | head -1 | cut -d: -f1)
        [ -n "$AL" ] && break
    done
    if [ -n "${AL:-}" ]; then
        CL=$(awk -v s=$AL 'NR>=s{d+=gsub(/{/,"{");d-=gsub(/}/,"}")}NR>s&&d<=0{print NR;exit}' "$CONTRACTS")
        sed -i "${CL}i\\\\tcommon.BytesToAddress([]byte{0x21}): \\&shakePrecompile{}, // SHAKE-256" "$CONTRACTS"
        info "Registered SHAKE (0x21) in $MAP"
    fi
else
    info "SHAKE (0x21) already installed"
fi
ok "Precompiles ready"

# ── Step 2 : Build geth ────────────────────────────────────────
echo ""
echo -e "${B}── Step 2 : Build geth (CGO_ENABLED=1) ──${N}"
cd "$GETH_DIR" && CGO_ENABLED=1 go build -tags "${VECOP_GO_TAGS:-}" -o build/bin/geth ./cmd/geth 2>&1 | tail -3
GETH_BIN="$GETH_DIR/build/bin/geth"
[ -x "$GETH_BIN" ] || die "geth not built"
ok "geth built"

# ── Step 3 : Start geth ────────────────────────────────────────
echo ""
echo -e "${B}── Step 3 : Start geth ──${N}"
GETH_DATA_DIR="$(mktemp -d /tmp/falcon-nist-XXXXXX)"
"$GETH_BIN" --dev --dev.period=0 --dev.gaslimit 500000000 --rpc.gascap 50000000 \
    --http --http.port="$GETH_PORT" --http.api="eth,net,web3" \
    --datadir="$GETH_DATA_DIR" --verbosity=1 2>"$GETH_DATA_DIR/geth.log" &
GETH_PID=$!
RPC="http://127.0.0.1:$GETH_PORT"
for i in $(seq 1 60); do cast block-number --rpc-url "$RPC" &>/dev/null && break; sleep 0.5; done
sleep 3
ACCOUNT=$(cast rpc --rpc-url "$RPC" eth_accounts | jq -r '.[0]')
ok "geth ready on $RPC"

# ── Step 4 : Build with forge ──────────────────────────────────
echo ""
echo -e "${B}── Step 4 : Build with forge ──${N}"
cd "$SOLIDITY_DIR"
forge build --force 2>&1 | tail -3
ok "forge build"

# ── Step 5 : Deploy ────────────────────────────────────────────
echo ""
echo -e "${B}── Step 5 : Deploy contracts ──${N}"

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

TEST_ADDR=$(deploy_with_addr ZKNOX_falcon_NVMpy_Test "$FALCON_ADDR")
[ -n "$TEST_ADDR" ] || die "test wrapper deploy failed"
ok "ZKNOX_falcon_NVMpy_Test → $TEST_ADDR"

sleep 1

# ── Step 6 : Compatibility tests ───────────────────────────────
echo ""
echo -e "${B}── Step 6 : Test vectors (falcon NIST KAT) ──${N}"

run_vector() {
    local idx="$1"
    local data
    data=$(python3 << PYEOF
import json
v = next(x for x in json.load(open("$VECTORS_JSON")) if x['n'] == $idx)
print(','.join(str(x) for x in v['s2']))
print(','.join(str(x) for x in v['pkc']))
print(v['msg_hex']); print(v['salt_hex'])
PYEOF
)
    local s2=$(echo "$data" | sed -n '1p')
    local pkc=$(echo "$data" | sed -n '2p')
    local msg=$(echo "$data" | sed -n '3p')
    local salt=$(echo "$data" | sed -n '4p')

    local cd
    cd=$(cast calldata "testVerify(bytes,bytes,uint256[],uint256[])" \
        "0x${msg}" "0x${salt}" "[${s2}]" "[${pkc}]" 2>/dev/null)
    local result
    result=$(timeout 90 cast call --rpc-url "$RPC" --from "$ACCOUNT" \
        "$TEST_ADDR" "$cd" 2>&1 || echo "")
    if echo "$result" | grep -qi "revert\|error\|0x$"; then
        if [ "$result" = "0x" ]; then
            fail "testVector$idx" "verify returned false"
        else
            fail "testVector$idx" "$(echo "$result" | head -1 | cut -c1-120)"
        fi
        return
    fi
    if [[ "$result" == *"01" ]] || [[ "$result" == *"0000000000000000000000000000000000000000000000000000000000000001" ]]; then
        ok "testVector$idx (verify returned true)"
    else
        fail "testVector$idx" "unexpected result: $(echo "$result" | head -1 | cut -c1-80)"
    fi
}

run_vector 0

# ── Step 7 : Gas benchmarks ────────────────────────────────────
echo ""
echo -e "${B}── Step 7 : Gas benchmark ──${N}"

calc_intrinsic() {
    local hex_data="${1#0x}"
    python3 -c "
data = bytes.fromhex('$hex_data')
print(21000 + sum(16 if b else 4 for b in data))
"
}

print_gas() {
    local label="$1"; local total="$2"; local data="$3"
    local intr=$(calc_intrinsic "$data")
    local exec=$((total - intr))
    printf "  ${C}  ..${N}  %-42s total=%'10d  intrinsic=%'7d  execution=%'10d\n" "$label" "$total" "$intr" "$exec"
}

V0_DATA=$(python3 << PYEOF
import json
v = next(x for x in json.load(open("$VECTORS_JSON")) if x['n'] == 0)
print(','.join(str(x) for x in v['s2']))
print(','.join(str(x) for x in v['pkc']))
print(v['msg_hex']); print(v['salt_hex'])
PYEOF
)
V0_S2=$(echo "$V0_DATA" | sed -n '1p')
V0_PKC=$(echo "$V0_DATA" | sed -n '2p')
V0_MSG=$(echo "$V0_DATA" | sed -n '3p')
V0_SALT=$(echo "$V0_DATA" | sed -n '4p')

echo ""
printf "  ${B}── Public API (verify + variants) ──${N}\n"

V_CALL=$(cast calldata "verify(bytes,bytes,uint256[],uint256[])" \
    "0x${V0_MSG}" "0x${V0_SALT}" "[${V0_S2}]" "[${V0_PKC}]" 2>/dev/null)
V_GAS=$(cast estimate --rpc-url "$RPC" --from "$ACCOUNT" "$FALCON_ADDR" "$V_CALL" 2>/dev/null || echo 0)
print_gas "verify (NIST, compact I/O)" "$V_GAS" "$V_CALL"

# hashToPoint isolated cost
HTP_CALL=$(cast calldata "gasHashToPoint(bytes,bytes)" \
    "0x${V0_SALT}" "0x${V0_MSG}" 2>/dev/null)
HTP_GAS=$(cast call --rpc-url "$RPC" --from "$ACCOUNT" "$FALCON_ADDR" "$HTP_CALL" 2>/dev/null | head -1)
HTP_VAL=$(printf '%d' "$HTP_GAS" 2>/dev/null || echo 0)
printf "  ${C}  ..${N}  %-42s execution=%'10d gas\n" "_hashToPointNIST_inline (kernel only)" "$HTP_VAL"

# halfMul kernel
HMK_CALL=$(cast calldata "gasHalfMulKernel(uint256[],uint256[])" \
    "[${V0_S2}]" "[${V0_PKC}]" 2>/dev/null)
HMK_GAS=$(cast call --rpc-url "$RPC" --from "$ACCOUNT" "$FALCON_ADDR" "$HMK_CALL" 2>/dev/null | head -1)
HMK_VAL=$(printf '%d' "$HMK_GAS" 2>/dev/null || echo 0)
printf "  ${C}  ..${N}  %-42s execution=%'10d gas\n" "halfMul kernel (no I/O)" "$HMK_VAL"

# ── Step 8 : Summary ───────────────────────────────────────────
echo ""
echo -e "${B}── Step 8 : Summary ──${N}"
echo ""
echo -e "${B}  Tests : $PASS passed, $FAIL failed${N}"
echo ""

V_EXEC=0
[ "$V_GAS" -gt 0 ] 2>/dev/null && V_EXEC=$((V_GAS - $(calc_intrinsic "$V_CALL")))

if [ "$V_EXEC" -gt 0 ]; then
    printf "  ${B}NIST falcon verify (NVMpy):${N}\n"
    printf "    %-50s = %'12d gas\n" "verify (precompile 0x20 + 0x21 SHAKE)" "$V_EXEC"
    [ "$HTP_VAL" -gt 0 ] && printf "    %-50s = %'12d gas\n" "  └─ hashToPointNIST kernel (SHAKE 0x21)" "$HTP_VAL"
    [ "$HMK_VAL" -gt 0 ] && printf "    %-50s = %'12d gas\n" "  └─ halfMul kernel (NTT × NTT precompile)" "$HMK_VAL"
fi

[ "$FAIL" -gt 0 ] && exit 1 || true
