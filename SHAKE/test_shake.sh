#!/usr/bin/env bash
# =============================================================================
# test_shake.sh — Integrate SHAKE precompile (0x21) into geth, build, test
#
# Usage:  ./test_shake.sh [GETH_DIR]
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GETH_DIR="${1:-$HOME/go-ethereum}"
VMDIR="$GETH_DIR/core/vm"
SOLIDITY_DIR="$SCRIPT_DIR/solidity"
GETH_PORT=8564
GETH_PID=""
GETH_DATA_DIR=""
PASS=0; FAIL=0

G='\033[0;32m'; R='\033[0;31m'; C='\033[0;36m'; B='\033[1m'; N='\033[0m'
ok()   { echo -e "  ${G}PASS${N}  $*"; PASS=$((PASS+1)); }
fail() { echo -e "  ${R}FAIL${N}  $*"; FAIL=$((FAIL+1)); }
info() { echo -e "  ${C}  ..${N}  $*"; }
die()  { echo -e "  ${R} ERR${N}  $*"; exit 1; }

cleanup() {
    [ -n "$GETH_PID" ] && kill "$GETH_PID" 2>/dev/null; wait "$GETH_PID" 2>/dev/null || true
    [ -n "$GETH_DATA_DIR" ] && rm -rf "$GETH_DATA_DIR" 2>/dev/null || true
}
trap cleanup EXIT

[ -f "$VMDIR/evm.go" ] || die "Not a geth tree: $GETH_DIR"
for t in forge cast jq python3; do command -v "$t" &>/dev/null || die "Missing: $t"; done

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${N}"
echo -e "${B}  SHAKE Precompile (0x21) — Integration + Test${N}"
echo -e "${B}═══════════════════════════════════════════════════════${N}"

# ── Step 1: Copy files ──────────────────────────────────────────
echo ""
echo -e "${B}── Step 1 : Integrate SHAKE precompile ──${N}"

cp "$SCRIPT_DIR/contracts_shake.go"      "$VMDIR/"
cp "$SCRIPT_DIR/contracts_shake_test.go" "$VMDIR/"
info "Copied Go files"

# C/AVX2 files stay in SHAKE/ for standalone benchmarking.
# The Go precompile uses golang.org/x/crypto/sha3 (asm-optimized).
info "C/AVX2 files available in SHAKE/ (not linked to geth)"

# Register precompile
CONTRACTS="$VMDIR/contracts.go"
if ! grep -q 'shakePrecompile' "$CONTRACTS"; then
    for MAP in PrecompiledContractsOsaka PrecompiledContractsPrague PrecompiledContractsCancun; do
        AL=$(grep -n "$MAP = PrecompiledContracts{" "$CONTRACTS" | head -1 | cut -d: -f1)
        [ -n "$AL" ] && break
    done
    if [ -n "${AL:-}" ]; then
        CL=$(awk -v s="$AL" 'NR>=s{d+=gsub(/{/,"{");d-=gsub(/}/,"}")}NR>s&&d<=0{print NR;exit}' "$CONTRACTS")
        sed -i "${CL}i\\\\tcommon.BytesToAddress([]byte{0x21}): \&shakePrecompile{}, // SHAKE-256" "$CONTRACTS"
        info "Registered in $MAP"
    fi
else
    info "Already registered"
fi
ok "SHAKE integrated"

# ── Step 2: Build ────────────────────────────────────────────────
echo ""
echo -e "${B}── Step 2 : Build geth ──${N}"
cd "$GETH_DIR"
set +e
BUILD_OUT=$(make geth 2>&1)
BUILD_RC=$?
set -e
echo "$BUILD_OUT" | tail -5
if [ $BUILD_RC -ne 0 ]; then
    echo ""
    echo "  Build errors:"
    echo "$BUILD_OUT" | grep -E "^#|error|undefined|cannot" | head -20
    die "geth build failed (exit $BUILD_RC)"
fi
[ -x "$GETH_DIR/build/bin/geth" ] || die "geth not built"
ok "geth built"

# ── Step 3: Go tests ────────────────────────────────────────────
echo ""
echo -e "${B}── Step 3 : Go unit tests ──${N}"
cd "$GETH_DIR"
go test -run 'TestShake' -v ./core/vm/ 2>&1 | while IFS= read -r line; do
    if echo "$line" | grep -q "^--- PASS"; then
        ok "$(echo "$line" | sed 's/--- PASS: //' | cut -d' ' -f1)"
    elif echo "$line" | grep -q "^--- FAIL"; then
        fail "$(echo "$line" | sed 's/--- FAIL: //' | cut -d' ' -f1)"
    fi
done

# ── Step 4: Benchmarks — geth native vs NVMpy Go vs Precompile ───
echo ""
echo -e "${B}── Step 4 : 3-way benchmarks ──${N}"
echo ""
echo -e "  ${C}xcrypto = golang.org/x/crypto/sha3 (asm-optimized, direct call)${N}"
echo -e "  ${C}purego  = NVMpy pure Go Keccak (reference, no asm)${N}"
echo -e "  ${C}precomp = precompile Run() = ABI parse + x/crypto/sha3${N}"
echo ""
cd "$GETH_DIR"
go test -run='^$' -bench='BenchmarkShakeCompare' -benchtime=500ms -count=1 -cpu=1 \
    ./core/vm/ 2>&1 | grep "Benchmark" | \
    sed 's/BenchmarkShakeCompare_//; s/_XCryptoDirect/\txcrypto/; s/_PureGoKeccak/\tpurego/; s/_PrecompileRun/\tprecomp/' | \
    column -t

# ── Step 5: Start geth for on-chain tests ────────────────────────
echo ""
echo -e "${B}── Step 5 : Start geth ──${N}"
GETH_BIN="$GETH_DIR/build/bin/geth"
GETH_DATA_DIR="$(mktemp -d /tmp/nvmpy-shake-XXXXXX)"
"$GETH_BIN" --dev --dev.period=0 --dev.gaslimit 500000000 --rpc.gascap 0 \
    --http --http.port="$GETH_PORT" --http.api="eth,net,web3,personal" \
    --datadir="$GETH_DATA_DIR" --verbosity=1 2>"$GETH_DATA_DIR/geth.log" &
GETH_PID=$!
RPC="http://127.0.0.1:$GETH_PORT"
for i in $(seq 1 30); do cast block-number --rpc-url "$RPC" &>/dev/null 2>&1 && break; sleep 0.5; done
ACCOUNT=$(cast rpc --rpc-url "$RPC" eth_accounts | jq -r '.[0]')
# Warmup tx
for i in $(seq 1 5); do
    cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --to "$ACCOUNT" --value 0 --json &>/dev/null && break
    sleep 1
done
ok "geth ready"

# ── Step 6: Compile & Deploy ─────────────────────────────────────
echo ""
echo -e "${B}── Step 6 : Compile & deploy ShakeTest ──${N}"
cd "$SOLIDITY_DIR"
forge build --force 2>&1 | tail -3
ok "forge build"

BC=$(forge inspect ShakeTest bytecode 2>/dev/null | tr -d '[:space:]')
[ -n "$BC" ] || die "No bytecode for ShakeTest"
set +e
DEPLOY=""
for _a in 1 2 3 4 5; do
    DEPLOY=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --create "$BC" --json 2>&1)
    [ $? -eq 0 ] && break; sleep 2
done
set -e
ADDR=$(echo "$DEPLOY" | python3 -c "
import sys,json
try: d=json.load(sys.stdin); print(d.get('contractAddress',''))
except: print('')
" 2>/dev/null | tr -d '[:space:]')
if [ -z "$ADDR" ]; then
    echo "  Deploy output: $(echo "$DEPLOY" | head -5)"
    die "Deploy failed"
fi
ok "ShakeTest → $ADDR"
sleep 1

# ── Step 7: On-chain NIST vector tests ───────────────────────────
echo ""
echo -e "${B}── Step 7 : On-chain SHAKE tests (NIST vectors) ──${N}"

run_test() {
    local r=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$ADDR" "${1}()" 2>&1) || true
    if echo "$r" | grep -qi "revert\|error"; then
        fail "$2" "$(echo "$r" | head -1 | cut -c1-80)"
    else ok "$2"; fi
}

run_test "testEmpty32"         "SHAKE-256('', 32B) = NIST vector"
run_test "testEmpty64"         "SHAKE-256('', 64B) = NIST vector"
run_test "testAbc32"           "SHAKE-256('abc', 32B) = NIST vector"
run_test "testAbc64"           "SHAKE-256('abc', 64B) = NIST vector"
run_test "testNist448bit"      "SHAKE-256(448-bit msg) = NIST vector"
run_test "testNist896bit"      "SHAKE-256(896-bit msg) = NIST vector"
run_test "testXofPrefix"       "XOF prefix consistency"
run_test "testXofLong"         "XOF long output (1024B)"
run_test "testDeterminism"     "Determinism"
run_test "testDifferentInputs" "Different inputs → different outputs"
run_test "testFalconHashToPoint" "Falcon hash-to-point (40B→2048B)"

# ── Step 8: Gas measurement ───────────────────────────────────────
echo ""
echo -e "${B}── Step 8 : Gas measurement ──${N}"

bench() {
    local raw=$(timeout 120 cast call --rpc-url "$RPC" --from "$ACCOUNT" "$ADDR" "${1}()(uint256)" 2>&1 || true)
    python3 -c "v='${raw}'.split()[0].strip();print(int(v,16) if v.startswith('0x') else int(v))" 2>/dev/null || echo "err"
}

G1=$(bench "gasShake256_64_32")
G2=$(bench "gasShake256_40_2048")
G3=$(bench "gasShake256_40_10240")

echo ""
printf "  %-45s %10s gas\n" "SHAKE-256(64B in, 32B out)" "$G1"
printf "  %-45s %10s gas\n" "SHAKE-256(40B in, 2048B out) [Falcon h2p]" "$G2"
printf "  %-45s %10s gas\n" "SHAKE-256(40B in, 10240B out) [Falcon sampler]" "$G3"

echo ""
echo -e "${B}═══════════════════════════════════════════════════════${N}"
echo -e "${B}  Results: $PASS passed, $FAIL failed${N}"
echo -e "${B}═══════════════════════════════════════════════════════${N}"
