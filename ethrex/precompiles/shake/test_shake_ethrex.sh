#!/usr/bin/env bash
set -euo pipefail

# ======================================================================
# test_shake_ethrex.sh — Smoke-test SHAKE-256 precompile via RPC.
#
# Steps:
#   1. cargo test -p ethrex-levm shake256        (11 unit tests)
#   2. Start ethrex --dev with vecop_avx2
#   3. SHAKE-256("") at 0x21 — NIST vector check
#   4. SHAKE-256("abc") at 0x21 — NIST vector check
#   5. Quick VECOP sanity (re-confirm 0x20 still works alongside 0x21)
#   6. Clean up
#
# Usage:
#   ./test_shake_ethrex.sh
#   ETHREX_DIR=/custom/path ./test_shake_ethrex.sh
#   KEEP_RUNNING=1 ./test_shake_ethrex.sh
# ======================================================================

ETHREX_DIR="${ETHREX_DIR:-$HOME/Desktop/github/ethrex}"
FEATURES="${FEATURES:-vecop_avx2}"
RPC="http://localhost:8545"
LOG=/tmp/ethrex_shake.log

CYAN='\033[0;36m'; GREEN='\033[0;32m'; RED='\033[0;31m'
YELLOW='\033[0;33m'; BOLD='\033[1m'; NC='\033[0m'
info()  { echo -e "${CYAN}[INFO]${NC}  $*"; }
ok()    { echo -e "${GREEN}[ OK ]${NC}  $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
fail()  { echo -e "${RED}[FAIL]${NC}  $*"; cleanup; exit 1; }

ETHREX_PID=""
cleanup() {
    if [ -n "${ETHREX_PID:-}" ] && [ "${KEEP_RUNNING:-0}" != "1" ]; then
        info "Stopping ethrex (PID $ETHREX_PID)"
        kill "$ETHREX_PID" 2>/dev/null || true
        wait "$ETHREX_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT INT TERM

echo ""
echo -e "${BOLD}=========================================================${NC}"
echo -e "${BOLD}  SHAKE-256 (0x21) smoke test on ethrex${NC}"
echo -e "${BOLD}=========================================================${NC}"
echo "  ethrex dir:  $ETHREX_DIR"
echo "  features:    $FEATURES"
echo ""

[ -d "$ETHREX_DIR" ] || fail "ETHREX_DIR not found: $ETHREX_DIR"

# ── Step 1: Unit tests ────────────────────────────────────────
info "Step 1: cargo test -p ethrex-levm shake256"
cd "$ETHREX_DIR"
cargo test -p ethrex-levm shake256 2>&1 | tail -15
ok "Unit tests done"

echo ""

# ── Step 2: Start ethrex ──────────────────────────────────────
if ss -tln 2>/dev/null | grep -q ":8545 "; then
    fail "Port 8545 already in use — stop existing process first"
fi
info "Step 2: starting ethrex --dev (features: $FEATURES, logs → $LOG)"
nohup cargo run --release --features "$FEATURES" -- --dev --datadir memory > "$LOG" 2>&1 &
ETHREX_PID=$!

info "Waiting for RPC (up to 180s)"
for i in $(seq 1 180); do
    if curl -s -X POST "$RPC" -H "Content-Type: application/json" \
        -d '{"jsonrpc":"2.0","method":"eth_blockNumber","params":[],"id":1}' 2>/dev/null \
        | grep -q '"result"'; then
        ok "RPC ready after ${i}s"; break
    fi
    if ! kill -0 "$ETHREX_PID" 2>/dev/null; then
        fail "ethrex exited unexpectedly — check $LOG"
    fi
    [ "$i" = "180" ] && fail "RPC did not come up in 180s — check $LOG"
    sleep 1
done

echo ""

# ── Step 3: SHAKE-256("") via eth_call ────────────────────────
# Expected first 32 bytes (NIST FIPS 202):
#   46b9dd2b0ba88d13233b3feb743eeb243fcd52ea62b81b82b50c27646ed5762f

info "Step 3: SHAKE-256 NIST vectors via eth_call to 0x21"

python3 - <<'PY'
import json, sys, urllib.request

RPC = "http://localhost:8545"
SHAKE = "0x0000000000000000000000000000000000000021"

def call(name, data, out_len, expected_hex):
    mode   = (256).to_bytes(32, "big")
    outlen = (out_len).to_bytes(32, "big")
    payload = "0x" + (mode + outlen + data).hex()

    req = {"jsonrpc": "2.0", "method": "eth_call",
           "params": [{"to": SHAKE, "data": payload}, "latest"], "id": 1}
    r = urllib.request.Request(RPC, data=json.dumps(req).encode(),
                               headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(r, timeout=10) as resp:
        out = json.loads(resp.read())
    if "error" in out:
        print(f"  \u2717 {name}: RPC error: {out['error']}")
        sys.exit(1)

    got_hex = out["result"][2:]  # strip 0x
    if got_hex.lower() != expected_hex.lower():
        print(f"  \u2717 {name}:")
        print(f"      got      0x{got_hex}")
        print(f"      expected 0x{expected_hex}")
        sys.exit(1)
    print(f"  \u2713 {name}")

# NIST FIPS 202 test vectors for SHAKE-256
call("SHAKE-256('')   32 bytes",
     b"", 32,
     "46b9dd2b0ba88d13233b3feb743eeb243fcd52ea62b81b82b50c27646ed5762f")

call("SHAKE-256('abc') 32 bytes",
     b"abc", 32,
     "483366601360a8771c6863080cc4114d8db44530f8f1e1ee4f94ea37e78b5739")

call("SHAKE-256(448-bit msg) 32 bytes",
     b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq", 32,
     "4d8c2dd2435a0128eefbb8c36f6f87133a7911e18d979ee1ae6be5d4fd2e3329")

call("SHAKE-256('')   64 bytes (XOF extension)",
     b"", 64,
     "46b9dd2b0ba88d13233b3feb743eeb243fcd52ea62b81b82b50c27646ed5762f"
     "d75dc4ddd8c0f200cb05019d67b592f6fc821c49479ab48640292eacb3b7c4be")
PY
ok "SHAKE-256 RPC tests passed"

echo ""

# ── Step 4: VECOP sanity (0x20 still alive next to 0x21) ──────
info "Step 4: VECOP sanity — quick ADD at 0x20"
PAYLOAD=$(python3 -c '
import sys
header = b"\x00" * 31 + b"+"
modulus = (0).to_bytes(32, "big")
in_bit  = (2).to_bytes(32, "big")
lanes = b"".join(v.to_bytes(4, "big") for v in [1, 2, 3, 4, 10, 20, 30, 40])
sys.stdout.write("0x" + (header + modulus + in_bit + lanes).hex())
')
RESP=$(curl -s -X POST "$RPC" -H "Content-Type: application/json" \
    -d "{\"jsonrpc\":\"2.0\",\"method\":\"eth_call\",\"params\":[{\"to\":\"0x0000000000000000000000000000000000000020\",\"data\":\"$PAYLOAD\"},\"latest\"],\"id\":1}" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["result"])')
EXPECTED="0x0000000b00000016000000210000002c"
if [ "$RESP" != "$EXPECTED" ]; then
    fail "VECOP regression: expected $EXPECTED, got $RESP"
fi
ok "  VECOP at 0x20 still bit-exact"

echo ""
ok "All smoke tests passed — VECOP (0x20) and SHAKE-256 (0x21) both live"
echo ""

if [ "${KEEP_RUNNING:-0}" = "1" ]; then
    info "KEEP_RUNNING=1 — leaving ethrex up at $RPC (PID $ETHREX_PID)"
    trap - EXIT
fi
