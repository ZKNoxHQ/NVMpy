#!/usr/bin/env bash
# =============================================================================
# test_h2p_nist.sh — Validate _hashToPointNIST_via_precompile against NIST
#                    test vectors using the SHAKE precompile (0x21).
#
# Stage B of the Falcon NIST verifier port: standalone validation of the
# critical primitive (hashToPointNIST) before integrating it into a full
# verifier.
#
# Usage:  ./test_h2p_nist.sh [GETH_DIR]
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GETH_DIR="${1:-$HOME/go-ethereum}"
VMDIR="$GETH_DIR/core/vm"
SOLIDITY_DIR="$SCRIPT_DIR/solidity"
SHAKE_DIR="$SCRIPT_DIR/SHAKE"
VECTORS_JSON="$SCRIPT_DIR/falcon_port/test_vectors_nist_h2p.json"
GETH_PORT=8565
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
[ -f "$VECTORS_JSON" ] || die "Missing $VECTORS_JSON — run extraction script first"
[ -f "$SHAKE_DIR/contracts_shake.go" ] || die "Missing $SHAKE_DIR/contracts_shake.go"
for t in forge cast jq python3; do command -v "$t" &>/dev/null || die "Missing: $t"; done

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${N}"
echo -e "${B}  hashToPointNIST via SHAKE precompile (0x21) — Test${N}"
echo -e "${B}═══════════════════════════════════════════════════════${N}"

# ── Step 1 : Integrate SHAKE precompile (0x21) ─────────────────
echo ""
echo -e "${B}── Step 1 : Integrate SHAKE precompile (0x21) ──${N}"

cp "$SHAKE_DIR/contracts_shake.go"      "$VMDIR/"
cp "$SHAKE_DIR/contracts_shake_test.go" "$VMDIR/" 2>/dev/null || true

CONTRACTS="$VMDIR/contracts.go"
if ! grep -q 'shakePrecompile' "$CONTRACTS"; then
    for MAP in PrecompiledContractsOsaka PrecompiledContractsPrague PrecompiledContractsCancun; do
        AL=$(grep -n "$MAP = PrecompiledContracts{" "$CONTRACTS" | head -1 | cut -d: -f1)
        [ -n "$AL" ] && break
    done
    if [ -n "${AL:-}" ]; then
        CL=$(awk -v s=$AL 'NR>=s{d+=gsub(/{/,"{");d-=gsub(/}/,"}")}NR>s&&d<=0{print NR;exit}' "$CONTRACTS")
        sed -i "${CL}i\\\\tcommon.BytesToAddress([]byte{0x21}): \\&shakePrecompile{}, // SHAKE-256" "$CONTRACTS"
        info "Registered shake in $MAP"
    fi
fi
ok "SHAKE precompile ready"

# ── Step 2 : Build geth ────────────────────────────────────────
echo ""
echo -e "${B}── Step 2 : Build geth ──${N}"
# Use the same env (build tags + CGO) as test_ethfalcon_nvmpy.sh so any
# previously-installed VECOP files (precompile or opcode) keep compiling.
source "$SCRIPT_DIR/nvmpy_env.sh" 2>/dev/null || true
cd "$GETH_DIR" && CGO_ENABLED=1 go build -tags "${VECOP_GO_TAGS:-}" -o build/bin/geth ./cmd/geth 2>&1 | tail -3
GETH_BIN="$GETH_DIR/build/bin/geth"
[ -x "$GETH_BIN" ] || die "geth not built"
ok "geth built"

# ── Step 3 : Start geth ────────────────────────────────────────
echo ""
echo -e "${B}── Step 3 : Start geth ──${N}"
GETH_DATA_DIR="$(mktemp -d /tmp/h2p-nist-XXXXXX)"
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

# ── Step 5 : Deploy contract ───────────────────────────────────
echo ""
echo -e "${B}── Step 5 : Deploy ──${N}"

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

H2P_ADDR=$(deploy_no_args ZKNOX_HashToPoint_NIST_NVMpy)
[ -n "$H2P_ADDR" ] || die "deploy failed"
ok "ZKNOX_HashToPoint_NIST_NVMpy → $H2P_ADDR"
sleep 1

# ── Step 6 : Validate against NIST test vectors ─────────────────
echo ""
echo -e "${B}── Step 6 : Bit-exact validation against NIST vectors ──${N}"

run_vector() {
    local idx="$1"
    local data
    data=$(python3 << PYEOF
import json
v = next(x for x in json.load(open("$VECTORS_JSON")) if x['n'] == $idx)
print(v['salt_hex'])
print(v['msg_hex'])
print(','.join(str(x) for x in v['expected_hashed']))
PYEOF
)
    local salt=$(echo "$data" | sed -n '1p')
    local msg=$(echo "$data" | sed -n '2p')
    local expected_csv=$(echo "$data" | sed -n '3p')

    local cd
    cd=$(cast calldata "hashToPointNIST(bytes,bytes)" "0x${salt}" "0x${msg}" 2>/dev/null)

    local result
    result=$(timeout 60 cast call --rpc-url "$RPC" --from "$ACCOUNT" \
        "$H2P_ADDR" "$cd" 2>&1 || echo "")
    if echo "$result" | grep -qi "revert\|error" || [ -z "$result" ]; then
        fail "vector$idx" "$(echo "$result" | head -1 | cut -c1-120)"
        return
    fi

    # Decode the returned uint256[]: it's a hex string starting with 0x...
    # Format: 0x [offset:32][len:32][512 × 32]
    # Skip first 64 bytes (offset + len), then read 512 × 32-byte words.
    local actual_csv
    actual_csv=$(python3 << PYEOF
import sys
hex_str = "$result".strip().lower()
if hex_str.startswith('0x'):
    hex_str = hex_str[2:]
# offset (32 bytes = 64 hex chars), length (32 bytes = 64 hex chars)
hex_str = hex_str[128:]  # skip offset + length
coeffs = []
for i in range(512):
    chunk = hex_str[i*64:(i+1)*64]
    if not chunk: break
    coeffs.append(int(chunk, 16))
if len(coeffs) != 512:
    print(f"FAIL_DECODE: only got {len(coeffs)} coeffs", file=sys.stderr)
    sys.exit(1)
print(','.join(str(x) for x in coeffs))
PYEOF
)
    if [ -z "$actual_csv" ]; then
        fail "vector$idx" "decode failed"
        return
    fi

    if [ "$actual_csv" = "$expected_csv" ]; then
        ok "vector$idx (512/512 coeffs match NIST reference)"
    else
        # Find first mismatch
        local mismatch
        mismatch=$(python3 << PYEOF
exp = [int(x) for x in "$expected_csv".split(',')]
act = [int(x) for x in "$actual_csv".split(',')]
for i, (a, b) in enumerate(zip(act, exp)):
    if a != b:
        print(f"first mismatch at coeff[{i}]: got {a}, expected {b}")
        break
else:
    print("len mismatch")
PYEOF
)
        fail "vector$idx" "$mismatch"
    fi
}

for vid in 0 1 2 3 4; do run_vector $vid; done

# ── Step 7 : Gas measurement ────────────────────────────────────
echo ""
echo -e "${B}── Step 7 : Gas cost ──${N}"

calc_intrinsic() {
    local hex_data="${1#0x}"
    python3 -c "
data = bytes.fromhex('$hex_data')
print(21000 + sum(16 if b else 4 for b in data))
"
}

V0_DATA=$(python3 << PYEOF
import json
v = next(x for x in json.load(open("$VECTORS_JSON")) if x['n'] == 0)
print(v['salt_hex']); print(v['msg_hex'])
PYEOF
)
SALT=$(echo "$V0_DATA" | sed -n '1p')
MSG=$(echo "$V0_DATA" | sed -n '2p')
CALL=$(cast calldata "hashToPointNIST(bytes,bytes)" "0x${SALT}" "0x${MSG}" 2>/dev/null)
GAS=$(cast estimate --rpc-url "$RPC" --from "$ACCOUNT" "$H2P_ADDR" "$CALL" 2>/dev/null || echo 0)
INTR=$(calc_intrinsic "$CALL")
EXEC=$((GAS - INTR))
printf "  ${C}  ..${N}  hashToPointNIST(salt, msg)  total=%'10d  intrinsic=%'7d  execution=%'10d\n" \
    "$GAS" "$INTR" "$EXEC"

# ── Step 8 : Summary ────────────────────────────────────────────
echo ""
echo -e "${B}── Summary ──${N}"
echo ""
echo -e "${B}  Tests : $PASS passed, $FAIL failed${N}"
echo ""
[ "$FAIL" -gt 0 ] && exit 1 || true
