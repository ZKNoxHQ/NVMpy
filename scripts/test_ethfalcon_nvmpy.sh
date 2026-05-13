#!/usr/bin/env bash
# =============================================================================
# test_ethfalcon_nvmpy.sh — Deploy and benchmark the NVMpy-accelerated ETHFALCON
#                           verifier against a geth patched with the VECOP
#                           precompile (0x20).
#
# Architecture:
#   solidity/src/ZKNOX_NTT_NVMpy_Fast.sol      (abstract, NTT primitives)
#   solidity/src/ZKNOX_HashToPoint_NVMpy.sol   (Keccak-CTR XOF helper)
#   solidity/src/ZKNOX_ethfalcon_NVMpy.sol     (verifier, inlined, packed-uint32)
#
# Optional baseline:
#   solidity/src/baseline/ZKNOX_ethfalcon_baseline.sol  (pure-Yul falcon)
#
# Usage:  ./test_ethfalcon_nvmpy.sh [GETH_DIR]
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$SCRIPT_DIR/nvmpy_env.sh" 2>/dev/null || true
GETH_DIR="${1:-$HOME/go-ethereum}"
VMDIR="$GETH_DIR/core/vm"
SOLIDITY_DIR="$SCRIPT_DIR/solidity"
FALCON_PORT="$SCRIPT_DIR/reference/falcon_port"
VECTORS_JSON="$SCRIPT_DIR/kat/test_vectors_all.json"
GETH_PORT=8562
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
for t in forge cast jq python3; do command -v "$t" &>/dev/null || die "Missing: $t"; done

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${N}"
echo -e "${B}  NVMpy ethfalcon — verify + bench${N}"
echo -e "${B}═══════════════════════════════════════════════════════${N}"

# ── Step 1 : Integrate precompile ───────────────────────────────
echo ""
echo -e "${B}── Step 1 : Integrate precompile (0x20) ──${N}"
bash "$SCRIPT_DIR/scripts/gen_default_gas.sh" 2>/dev/null || true
(cd "$GETH_DIR" && git checkout core/vm/gas_table.go 2>/dev/null) || true
cp "$SCRIPT_DIR/precompile/contracts_vecop.go"          "$VMDIR/"
cp "$SCRIPT_DIR/precompile/contracts_vecop_run.go"       "$VMDIR/"
cp "$SCRIPT_DIR/precompile/contracts_vecop_run_avx2.go"  "$VMDIR/" 2>/dev/null || true
rm -f "$VMDIR/contracts_vecop_cgo.go"
cp "$SCRIPT_DIR/precompile/vecop_gas_table.go"           "$VMDIR/"

CONTRACTS="$VMDIR/contracts.go"
if ! grep -q 'vecOpPrecompile' "$CONTRACTS"; then
    for MAP in PrecompiledContractsOsaka PrecompiledContractsPrague PrecompiledContractsCancun; do
        AL=$(grep -n "$MAP = PrecompiledContracts{" "$CONTRACTS" | head -1 | cut -d: -f1)
        [ -n "$AL" ] && break
    done
    if [ -n "${AL:-}" ]; then
        CL=$(awk -v s=$AL 'NR>=s{d+=gsub(/{/,"{");d-=gsub(/}/,"}")}NR>s&&d<=0{print NR;exit}' "$CONTRACTS")
        sed -i "${CL}i\\\\tcommon.BytesToAddress([]byte{0x20}): \\&vecOpPrecompile{}, // VECOP" "$CONTRACTS"
        info "Registered in $MAP"
    fi
fi
ok "Precompile ready"

# ── Step 2 : Build geth ─────────────────────────────────────────
echo ""
echo -e "${B}── Step 2 : Build geth (CGO_ENABLED=1) ──${N}"
cd "$GETH_DIR" && CGO_ENABLED=1 go build -tags "${VECOP_GO_TAGS:-}" -o build/bin/geth ./cmd/geth 2>&1 | tail -3
GETH_BIN="$GETH_DIR/build/bin/geth"
[ -x "$GETH_BIN" ] || die "geth not built"
ok "geth built"

# ── Step 3 : Start geth ─────────────────────────────────────────
echo ""
echo -e "${B}── Step 3 : Start geth ──${N}"
GETH_DATA_DIR="$(mktemp -d /tmp/nvmpy-ethfalcon-XXXXXX)"
"$GETH_BIN" --dev --dev.period=0 --dev.gaslimit 500000000 --rpc.gascap 50000000 \
    --http --http.port="$GETH_PORT" --http.api="eth,net,web3" \
    --datadir="$GETH_DATA_DIR" --verbosity=1 2>"$GETH_DATA_DIR/geth.log" &
GETH_PID=$!
RPC="http://127.0.0.1:$GETH_PORT"
for i in $(seq 1 60); do cast block-number --rpc-url "$RPC" &>/dev/null && break; sleep 0.5; done
sleep 3
ACCOUNT=$(cast rpc --rpc-url "$RPC" eth_accounts | jq -r '.[0]')
ok "geth ready on $RPC (account: $ACCOUNT)"

# ── Step 4 : Build with forge ───────────────────────────────────
echo ""
echo -e "${B}── Step 4 : Build with forge ──${N}"
cd "$SOLIDITY_DIR"
forge build --force 2>&1 | tail -3
ok "forge build"

# ── Step 5 : Deploy contracts ───────────────────────────────────
echo ""
echo -e "${B}── Step 5 : Deploy contracts ──${N}"

deploy_no_args() {
    local contract="$1"
    local bc=$(forge inspect "$contract" bytecode 2>/dev/null | tr -d '[:space:]')
    [ -n "$bc" ] || { echo ""; return 1; }
    local out
    for _a in 1 2 3 4 5 6 7 8; do
        out=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked \
            --gas-limit 10000000 --create "$bc" --json 2>&1) && break
        sleep 3
    done
    echo "$out" | python3 -c "import sys,json;d=json.load(sys.stdin);print(d.get('contractAddress',''))" 2>/dev/null | tr -d '[:space:]'
}

deploy_with_args() {
    local contract="$1" enc_args="$2"
    local bc=$(forge inspect "$contract" bytecode 2>/dev/null | tr -d '[:space:]')
    [ -n "$bc" ] || { echo ""; return 1; }
    local bc_with_args="${bc}${enc_args}"
    local out
    for _a in 1 2 3 4 5 6 7 8; do
        out=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked \
            --gas-limit 10000000 --create "$bc_with_args" --json 2>&1) && break
        sleep 3
    done
    echo "$out" | python3 -c "import sys,json;d=json.load(sys.stdin);print(d.get('contractAddress',''))" 2>/dev/null | tr -d '[:space:]'
}

ETHFALCON_ADDR=$(deploy_no_args ZKNOX_ethfalcon_NVMpy)
[ -n "$ETHFALCON_ADDR" ] || die "deploy ZKNOX_ethfalcon_NVMpy failed"
ok "ZKNOX_ethfalcon_NVMpy → $ETHFALCON_ADDR"

TEST_CTOR=$(cast abi-encode "constructor(address)" "$ETHFALCON_ADDR" | sed 's/^0x//')
TEST_ADDR=$(deploy_with_args ZKNOX_ethfalcon_NVMpy_Test "$TEST_CTOR")
[ -n "$TEST_ADDR" ] || die "deploy ZKNOX_ethfalcon_NVMpy_Test failed"
ok "ZKNOX_ethfalcon_NVMpy_Test → $TEST_ADDR"

BASELINE_ADDR=""
if [ -f "$SOLIDITY_DIR/src/baseline/ZKNOX_ethfalcon_baseline.sol" ] || \
   [ -f "$SOLIDITY_DIR/src_baseline/ZKNOX_ethfalcon_baseline.sol" ]; then
    # Show what forge sees
    BC=$(cd "$SOLIDITY_DIR" && forge inspect ZKNOX_ethfalcon_baseline bytecode 2>&1 || echo "FAIL")
    BC_CLEAN=$(echo "$BC" | tr -d '[:space:]')
    BC_LEN=${#BC_CLEAN}
    if [ "$BC_LEN" -lt 100 ]; then
        info "baseline: forge inspect failed (len=$BC_LEN). Output: $(echo "$BC" | head -1 | cut -c1-120)"
    else
        info "baseline: forge bytecode OK ($BC_LEN chars)"
        BASELINE_ADDR=$(deploy_no_args ZKNOX_ethfalcon_baseline 2>&1 || echo "DEPLOY_FAILED")
        if [[ "$BASELINE_ADDR" =~ ^0x[a-fA-F0-9]{40}$ ]]; then
            ok "ZKNOX_ethfalcon_baseline (pure-Yul ref) → $BASELINE_ADDR"
        else
            info "baseline deploy failed: $(echo "$BASELINE_ADDR" | head -1 | cut -c1-120)"
            BASELINE_ADDR=""
        fi
    fi
else
    info "no baseline sol file found (skipping)"
fi
sleep 1

# ── Step 6 : Compatibility tests ────────────────────────────────
echo ""
echo -e "${B}── Step 6 : Test vectors (falcon compatibility) ──${N}"

run_vector() {
    local idx="$1"
    local data=$(python3 << PYEOF
import json
v = next(x for x in json.load(open("$VECTORS_JSON")) if x['n'] == $idx)
print(v['msg_hex']); print(v['salt_hex'])
print(','.join(str(x) for x in v['s2']))
print(','.join(str(x) for x in v['pkc']))
PYEOF
)
    local msg=$(echo "$data" | sed -n '1p')
    local salt=$(echo "$data" | sed -n '2p')
    local s2=$(echo "$data" | sed -n '3p')
    local pkc=$(echo "$data" | sed -n '4p')
    local cd=$(cast calldata "testVerify(bytes,bytes,uint256[],uint256[])" \
        "0x${msg}" "0x${salt}" "[${s2}]" "[${pkc}]" 2>/dev/null)
    if [ -z "$cd" ]; then
        fail "testVector$idx" "calldata encoding failed"; return
    fi
    local r=$(timeout 180 cast call --rpc-url "$RPC" --from "$ACCOUNT" \
        "$TEST_ADDR" "$cd" 2>&1 || true)
    if echo "$r" | grep -qi "revert\|error"; then
        fail "testVector$idx" "$(echo "$r" | head -1 | cut -c1-120)"
    elif echo "$r" | grep -qi "0x0000.*0001"; then
        ok "testVector$idx"
    else
        fail "testVector$idx" "unexpected: $(echo "$r" | head -1 | cut -c1-100)"
    fi
}

for vid in 0 1 2 3 4; do run_vector $vid; done

# ── Step 7 : Gas benchmark ─────────────────────────────────────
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
    local label="$1" total="$2" call="$3"
    if [ "$total" = "n/a" ] || [ -z "$total" ] || [ "$total" = "0" ]; then
        info "$label: n/a"; return
    fi
    local intr=$(calc_intrinsic "$call")
    local exec_g=$((total - intr))
    printf "  ${C}  ..${N}  %-40s total=%'10d  intrinsic=%'7d  execution=%'10d\n" \
        "$label" "$total" "$intr" "$exec_g"
}

echo ""
echo "  ── NVMpy verify (precompile 0x20 + inlined NTT) ──"
NVMPY_TOTAL=0
for vid in 0 1 2 3 4; do
    DATA=$(python3 << PYEOF
import json
v = next(x for x in json.load(open("$VECTORS_JSON")) if x['n'] == $vid)
print(v['msg_hex']); print(v['salt_hex'])
print(','.join(str(x) for x in v['s2']))
print(','.join(str(x) for x in v['pkc']))
PYEOF
)
    MSG=$(echo "$DATA" | sed -n '1p')
    SALT=$(echo "$DATA" | sed -n '2p')
    S2=$(echo "$DATA" | sed -n '3p')
    PKC=$(echo "$DATA" | sed -n '4p')
    CALL=$(cast calldata "verify(bytes,bytes,uint256[],uint256[])" \
        "0x${MSG}" "0x${SALT}" "[${S2}]" "[${PKC}]" 2>/dev/null)
    GAS=$(cast estimate --rpc-url "$RPC" --from "$ACCOUNT" "$ETHFALCON_ADDR" "$CALL" 2>/dev/null || echo 0)
    print_gas "verify(vector$vid)" "$GAS" "$CALL"
    if [ "$GAS" != "0" ] && [ -n "$GAS" ]; then
        EXEC=$((GAS - $(calc_intrinsic "$CALL")))
        NVMPY_TOTAL=$((NVMPY_TOTAL + EXEC))
    fi
done
NVMPY_AVG=$((NVMPY_TOTAL / 5))

BASELINE_AVG=0
if [ -n "$BASELINE_ADDR" ]; then
    echo ""
    echo "  ── Baseline pure-Yul ZKNOX_ethfalcon ──"
    BASELINE_TOTAL=0
    for vid in 0 1 2 3 4; do
        DATA=$(python3 << PYEOF
import json
v = next(x for x in json.load(open("$VECTORS_JSON")) if x['n'] == $vid)
print(v['msg_hex']); print(v['salt_hex'])
print(','.join(str(x) for x in v['s2']))
print(','.join(str(x) for x in v['pkc']))
PYEOF
)
        MSG=$(echo "$DATA" | sed -n '1p')
        SALT=$(echo "$DATA" | sed -n '2p')
        S2=$(echo "$DATA" | sed -n '3p')
        PKC=$(echo "$DATA" | sed -n '4p')
        CALL=$(cast calldata "verify(bytes,bytes,uint256[],uint256[])" \
            "0x${MSG}" "0x${SALT}" "[${S2}]" "[${PKC}]" 2>/dev/null)
        GAS=$(cast estimate --rpc-url "$RPC" --from "$ACCOUNT" "$BASELINE_ADDR" "$CALL" 2>/dev/null || echo 0)
        print_gas "baseline.verify(vector$vid)" "$GAS" "$CALL"
        if [ "$GAS" != "0" ] && [ -n "$GAS" ]; then
            EXEC=$((GAS - $(calc_intrinsic "$CALL")))
            BASELINE_TOTAL=$((BASELINE_TOTAL + EXEC))
        fi
    done
    BASELINE_AVG=$((BASELINE_TOTAL / 5))
fi

# ── Component decomposition: isolated kernel costs (no I/O marshalling)
echo ""
echo "  ── Kernel costs in isolation (calls gasNNN() returning gasleft() delta) ──"

# Pull vector 0 once
V0_DATA=$(python3 << PYEOF
import json
v = next(x for x in json.load(open("$VECTORS_JSON")) if x['n'] == 0)
print(','.join(str(x) for x in v['s2']))
print(','.join(str(x) for x in v['pkc']))
# Compact hashed for verifyCore API
hashed = v['hashed']
compact = [0] * 32
for i, c in enumerate(hashed):
    compact[i // 16] |= (c & 0xFFFF) << ((i % 16) * 16)
print(','.join(str(x) for x in compact))
print(v['msg_hex'])
print(v['salt_hex'])
# Packed uint32 BE bytes for s2 and ntth (from compact)
def compact_to_packed(c_arr):
    b = bytearray(2048)
    for w in range(32):
        word = c_arr[w]
        for j in range(16):
            val = (word >> (j * 16)) & 0xFFFF
            idx = (16 * w + j) * 4
            b[idx+2] = (val >> 8) & 0xFF
            b[idx+3] = val & 0xFF
    return b.hex()
# Packed uint32 BE bytes for hashed (from expanded uint256[])
def expanded_to_packed(exp):
    b = bytearray(2048)
    for i, val in enumerate(exp):
        idx = i * 4
        b[idx]   = (val >> 24) & 0xFF
        b[idx+1] = (val >> 16) & 0xFF
        b[idx+2] = (val >> 8)  & 0xFF
        b[idx+3] = val         & 0xFF
    return b.hex()
print(compact_to_packed(v['s2']))
print(compact_to_packed(v['pkc']))
print(expanded_to_packed(v['hashed']))
PYEOF
)
V0_S2=$(echo "$V0_DATA" | sed -n '1p')
V0_PKC=$(echo "$V0_DATA" | sed -n '2p')
V0_HASHED_CPCT=$(echo "$V0_DATA" | sed -n '3p')
V0_MSG=$(echo "$V0_DATA" | sed -n '4p')
V0_SALT=$(echo "$V0_DATA" | sed -n '5p')
V0_S2_PACKED=$(echo "$V0_DATA" | sed -n '6p')
V0_PKC_PACKED=$(echo "$V0_DATA" | sed -n '7p')
V0_HASHED_PACKED=$(echo "$V0_DATA" | sed -n '8p')

# 1. Raw NTT forward kernel (precompile staticcalls + buffer ops, no I/O)
RAW_NTT_FWD=$(cast call --rpc-url "$RPC" --from "$ACCOUNT" "$ETHFALCON_ADDR" \
    "gasNttFwdPacked()(uint256)" 2>/dev/null | head -1 | awk '{print $1}')
printf "  ${C}  ..${N}  %-40s execution=%'10d gas\n" \
    "_nttFwdPacked (kernel only)" "${RAW_NTT_FWD:-0}"

# 2. Raw NTT inverse kernel
RAW_NTT_INV=$(cast call --rpc-url "$RPC" --from "$ACCOUNT" "$ETHFALCON_ADDR" \
    "gasNttInvPacked()(uint256)" 2>/dev/null | head -1 | awk '{print $1}')
printf "  ${C}  ..${N}  %-40s execution=%'10d gas\n" \
    "_nttInvPacked (kernel only)" "${RAW_NTT_INV:-0}"

# 3. Raw VECMULMOD via precompile
RAW_VECMUL=$(cast call --rpc-url "$RPC" --from "$ACCOUNT" "$ETHFALCON_ADDR" \
    "gasVecMulModPacked()(uint256)" 2>/dev/null | head -1 | awk '{print $1}')
printf "  ${C}  ..${N}  %-40s execution=%'10d gas\n" \
    "_vecMulModPacked (1 staticcall MUL)" "${RAW_VECMUL:-0}"

# 4. Full HALFMUL kernel (2 NTTs + vecmul + 2 unpack + mcopy, no I/O)
HMK_CALL=$(cast calldata "gasHalfMulKernel(uint256[],uint256[])" \
    "[${V0_S2}]" "[${V0_PKC}]" 2>/dev/null)
HMK_GAS=$(cast call --rpc-url "$RPC" --from "$ACCOUNT" "$ETHFALCON_ADDR" "$HMK_CALL" 2>/dev/null | head -1 | awk '{print $1}')
printf "  ${C}  ..${N}  %-40s execution=%'10d gas\n" \
    "halfMul kernel (no I/O)" "${HMK_GAS:-0}"

# 4b. Full HALFMUL kernel PACKED (no unpack, no pack — direct mcopy)
HMKP_CALL=$(cast calldata "gasHalfMulPackedKernel(bytes,bytes)" \
    "0x${V0_S2_PACKED}" "0x${V0_PKC_PACKED}" 2>/dev/null)
HMKP_GAS=$(cast call --rpc-url "$RPC" --from "$ACCOUNT" "$ETHFALCON_ADDR" "$HMKP_CALL" 2>/dev/null | head -1 | awk '{print $1}')
printf "  ${C}  ..${N}  %-40s execution=%'10d gas\n" \
    "halfMul kernel PACKED (no unpack)" "${HMKP_GAS:-0}"

# 5. hashToPoint isolated (expanded writer, used by verify)
HTP_CALL=$(cast calldata "gasHashToPoint(bytes,bytes)" "0x${V0_SALT}" "0x${V0_MSG}" 2>/dev/null)
HTP_GAS=$(cast call --rpc-url "$RPC" --from "$ACCOUNT" "$ETHFALCON_ADDR" "$HTP_CALL" 2>/dev/null | head -1 | awk '{print $1}')
printf "  ${C}  ..${N}  %-40s execution=%'10d gas\n" \
    "_hashToPointEVMInline (expanded, 16KB)" "${HTP_GAS:-0}"

# 6. hashToPoint compact (used when hashed crosses ABI boundary)
HTPC_CALL=$(cast calldata "gasHashToPointCompact(bytes,bytes)" "0x${V0_SALT}" "0x${V0_MSG}" 2>/dev/null)
HTPC_GAS=$(cast call --rpc-url "$RPC" --from "$ACCOUNT" "$ETHFALCON_ADDR" "$HTPC_CALL" 2>/dev/null | head -1 | awk '{print $1}')
printf "  ${C}  ..${N}  %-40s execution=%'10d gas\n" \
    "_hashToPointEVMCompact (1KB)" "${HTPC_GAS:-0}"

# Capture ints for summary
[ -z "$RAW_NTT_FWD" ] && RAW_NTT_FWD=0
[ -z "$RAW_NTT_INV" ] && RAW_NTT_INV=0
[ -z "$RAW_VECMUL" ] && RAW_VECMUL=0
[ -z "$HMK_GAS" ] && HMK_GAS=0
[ -z "$HMKP_GAS" ] && HMKP_GAS=0
[ -z "$HTP_GAS" ] && HTP_GAS=0
[ -z "$HTPC_GAS" ] && HTPC_GAS=0

# Also bench the high-level public APIs (for comparison with the kernel costs)
echo ""
echo "  ── Public API costs (includes calldata + return marshalling) ──"

VC_CALL=$(cast calldata "verifyCore(uint256[],uint256[],uint256[])" \
    "[${V0_S2}]" "[${V0_PKC}]" "[${V0_HASHED_CPCT}]" 2>/dev/null)
VC_GAS=$(cast estimate --rpc-url "$RPC" --from "$ACCOUNT" "$ETHFALCON_ADDR" "$VC_CALL" 2>/dev/null || echo 0)
print_gas "verifyCore (public API)" "$VC_GAS" "$VC_CALL"

HM_CALL=$(cast calldata "halfMul(uint256[],uint256[])" "[${V0_S2}]" "[${V0_PKC}]" 2>/dev/null)
HM_GAS=$(cast estimate --rpc-url "$RPC" --from "$ACCOUNT" "$ETHFALCON_ADDR" "$HM_CALL" 2>/dev/null || echo 0)
print_gas "halfMul (public API, compact I/O)" "$HM_GAS" "$HM_CALL"

# Packed-I/O variants (API)
VP_CALL=$(cast calldata "verifyPacked(bytes,bytes,bytes,bytes)" \
    "0x${V0_MSG}" "0x${V0_SALT}" "0x${V0_S2_PACKED}" "0x${V0_PKC_PACKED}" 2>/dev/null)
VP_GAS=$(cast estimate --rpc-url "$RPC" --from "$ACCOUNT" "$ETHFALCON_ADDR" "$VP_CALL" 2>/dev/null || echo 0)
print_gas "verifyPacked (public, packed u32 I/O)" "$VP_GAS" "$VP_CALL"

HMP_CALL=$(cast calldata "halfMulPacked(bytes,bytes)" \
    "0x${V0_S2_PACKED}" "0x${V0_PKC_PACKED}" 2>/dev/null)
HMP_GAS=$(cast estimate --rpc-url "$RPC" --from "$ACCOUNT" "$ETHFALCON_ADDR" "$HMP_CALL" 2>/dev/null || echo 0)
print_gas "halfMulPacked (public, packed u32 I/O)" "$HMP_GAS" "$HMP_CALL"

VCP_CALL=$(cast calldata "verifyCorePacked(bytes,bytes,bytes)" \
    "0x${V0_S2_PACKED}" "0x${V0_PKC_PACKED}" "0x${V0_HASHED_PACKED}" 2>/dev/null)
VCP_GAS=$(cast estimate --rpc-url "$RPC" --from "$ACCOUNT" "$ETHFALCON_ADDR" "$VCP_CALL" 2>/dev/null || echo 0)
print_gas "verifyCorePacked (fully packed I/O)" "$VCP_GAS" "$VCP_CALL"

NTT_DATA=$(python3 << PYEOF
import sys; sys.path.insert(0, "$FALCON_PORT")
from falcon_test_vectors import f_12289_512, f_ntt_12289_512
print(','.join(str(x) for x in f_12289_512))
print(','.join(str(x) for x in f_ntt_12289_512))
PYEOF
)
F_LIST=$(echo "$NTT_DATA"     | sed -n '1p')
F_NTT_LIST=$(echo "$NTT_DATA" | sed -n '2p')

NF_CALL=$(cast calldata "nttForward(uint256[])" "[${F_LIST}]" 2>/dev/null)
NF_GAS=$(cast estimate --rpc-url "$RPC" --from "$ACCOUNT" "$ETHFALCON_ADDR" "$NF_CALL" 2>/dev/null || echo 0)
print_gas "nttForward (public, expanded I/O)" "$NF_GAS" "$NF_CALL"

NI_CALL=$(cast calldata "nttInverse(uint256[])" "[${F_NTT_LIST}]" 2>/dev/null)
NI_GAS=$(cast estimate --rpc-url "$RPC" --from "$ACCOUNT" "$ETHFALCON_ADDR" "$NI_CALL" 2>/dev/null || echo 0)
print_gas "nttInverse (public, expanded I/O)" "$NI_GAS" "$NI_CALL"

VC_EXEC=0; HM_EXEC=0; NF_EXEC=0; NI_EXEC=0; VP_EXEC=0; HMP_EXEC=0; VCP_EXEC=0
[ "$VC_GAS"  -gt 0 ] 2>/dev/null && VC_EXEC=$((VC_GAS - $(calc_intrinsic "$VC_CALL")))
[ "$HM_GAS"  -gt 0 ] 2>/dev/null && HM_EXEC=$((HM_GAS - $(calc_intrinsic "$HM_CALL")))
[ "$NF_GAS"  -gt 0 ] 2>/dev/null && NF_EXEC=$((NF_GAS - $(calc_intrinsic "$NF_CALL")))
[ "$NI_GAS"  -gt 0 ] 2>/dev/null && NI_EXEC=$((NI_GAS - $(calc_intrinsic "$NI_CALL")))
[ "$VP_GAS"  -gt 0 ] 2>/dev/null && VP_EXEC=$((VP_GAS - $(calc_intrinsic "$VP_CALL")))
[ "$HMP_GAS" -gt 0 ] 2>/dev/null && HMP_EXEC=$((HMP_GAS - $(calc_intrinsic "$HMP_CALL")))
[ "$VCP_GAS" -gt 0 ] 2>/dev/null && VCP_EXEC=$((VCP_GAS - $(calc_intrinsic "$VCP_CALL")))

# ── Step 8 : Summary ─────────────────────────────────────────
echo ""
echo -e "${B}── Step 8 : Summary ──${N}"
echo ""
echo -e "${B}  Tests : $PASS passed, $FAIL failed${N}"
echo ""
printf "  ${B}Verify execution gas (avg over 5 vectors):${N}\n"
[ "$NVMPY_AVG"    -gt 0 ] && printf "    NVMpy  (precompile 0x20)             = %'12d gas\n" "$NVMPY_AVG"
[ "$BASELINE_AVG" -gt 0 ] && printf "    Baseline (pure-Yul falcon)           = %'12d gas\n" "$BASELINE_AVG"

if [ "$NVMPY_AVG" -gt 0 ] && [ "$BASELINE_AVG" -gt 0 ]; then
    SAV=$((BASELINE_AVG - NVMPY_AVG))
    if [ "$SAV" -gt 0 ]; then
        RATIO=$(python3 -c "print(f'{$BASELINE_AVG / $NVMPY_AVG:.2f}')")
        PCT=$(python3 -c "print(f'{100 * $SAV / $BASELINE_AVG:.1f}')")
        printf "    ${G}→ NVMpy is %sx faster than baseline (%s%% saved, %'d gas)${N}\n" \
            "$RATIO" "$PCT" "$SAV"
    else
        printf "    ${R}→ NVMpy is slower by %'d gas${N}\n" "$((-SAV))"
    fi
fi

# Component breakdown (one sample, vector 0)
echo ""
printf "  ${B}Kernel costs in isolation (vector 0, gasleft() based):${N}\n"
[ "${RAW_NTT_FWD:-0}" -gt 0 ] 2>/dev/null && printf "    _nttFwdPacked    (precompile + buffer ops) = %'12d gas\n" "$RAW_NTT_FWD"
[ "${RAW_NTT_INV:-0}" -gt 0 ] 2>/dev/null && printf "    _nttInvPacked    (precompile + buffer ops) = %'12d gas\n" "$RAW_NTT_INV"
[ "${RAW_VECMUL:-0}" -gt 0 ] 2>/dev/null && printf "    _vecMulModPacked (1 staticcall MUL)        = %'12d gas\n" "$RAW_VECMUL"
[ "${HMK_GAS:-0}"    -gt 0 ] 2>/dev/null && printf "    halfMul kernel          (compact I/O, 2×unpack)   = %'12d gas\n" "$HMK_GAS"
[ "${HMKP_GAS:-0}"   -gt 0 ] 2>/dev/null && printf "    halfMul kernel PACKED  (no unpack, pure kernel)   = %'12d gas\n" "$HMKP_GAS"
[ "${HTP_GAS:-0}"    -gt 0 ] 2>/dev/null && printf "    _hashToPointEVM  (expanded, 16KB)          = %'12d gas\n" "$HTP_GAS"
[ "${HTPC_GAS:-0}"   -gt 0 ] 2>/dev/null && printf "    _hashToPointEVMCompact (1KB)               = %'12d gas\n" "$HTPC_GAS"

echo ""
printf "  ${B}Public API costs (with calldata + return marshalling):${N}\n"
[ "$VC_EXEC"  -gt 0 ] && printf "    verifyCore  (compact I/O)                  = %'12d gas\n" "$VC_EXEC"
[ "$VCP_EXEC" -gt 0 ] && printf "    verifyCorePacked (fully packed I/O)        = %'12d gas\n" "$VCP_EXEC"
[ "$VP_EXEC"  -gt 0 ] && printf "    verifyPacked (packed u32 I/O)              = %'12d gas\n" "$VP_EXEC"
[ "$HM_EXEC"  -gt 0 ] && printf "    halfMul     (compact I/O)                  = %'12d gas\n" "$HM_EXEC"
[ "$HMP_EXEC" -gt 0 ] && printf "    halfMulPacked (packed u32 I/O)             = %'12d gas\n" "$HMP_EXEC"
[ "$NF_EXEC"  -gt 0 ] && printf "    nttForward  (expanded I/O)                 = %'12d gas\n" "$NF_EXEC"
[ "$NI_EXEC"  -gt 0 ] && printf "    nttInverse  (expanded I/O)                 = %'12d gas\n" "$NI_EXEC"

echo ""

[ "$FAIL" -gt 0 ] && exit 1 || true
