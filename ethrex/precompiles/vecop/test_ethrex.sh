#!/usr/bin/env bash
set -euo pipefail

# ======================================================================
# test_ethrex.sh — End-to-end smoke test for VECOP on ethrex
#
# Spawns `ethrex --dev` in the background, runs two staticcalls against
# 0x20 (ADD without modulus, MUL mod q=12289 — both Falcon-relevant),
# checks bit-exact outputs, then kills the node.
#
# Usage:
#   ./test_ethrex.sh                          # default ETHREX_DIR
#   ETHREX_DIR=/custom/path ./test_ethrex.sh
#   KEEP_RUNNING=1 ./test_ethrex.sh           # leave ethrex up after tests
# ======================================================================

ETHREX_DIR="${ETHREX_DIR:-$HOME/Desktop/github/ethrex}"
RPC="http://localhost:8545"
LOG=/tmp/ethrex_test.log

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

[ -d "$ETHREX_DIR" ] || fail "ETHREX_DIR not found: $ETHREX_DIR"

# ----- 1. Make sure port 8545 is free -----
info "Checking port 8545"
if ss -tln 2>/dev/null | grep -q ":8545 "; then
    fail "Port 8545 already in use — kill the existing process first"
fi

# ----- 2. Start ethrex --dev in background -----
info "Starting ethrex --dev (logs → $LOG)"
cd "$ETHREX_DIR"
# `cargo run --release` reuses the cached binary; first run compiles, subsequent
# runs start instantly.
nohup cargo run --release -- --dev --datadir memory > "$LOG" 2>&1 &
ETHREX_PID=$!
info "  PID: $ETHREX_PID"

# ----- 3. Wait for RPC to be ready -----
info "Waiting for RPC to come up (up to 180s — first build can take a while)"
READY=0
for i in $(seq 1 180); do
    if curl -s -X POST "$RPC" -H "Content-Type: application/json" \
        -d '{"jsonrpc":"2.0","method":"eth_blockNumber","params":[],"id":1}' 2>/dev/null \
        | grep -q '"result"'; then
        READY=1
        ok "RPC ready after ${i}s"
        break
    fi
    if ! kill -0 "$ETHREX_PID" 2>/dev/null; then
        fail "ethrex exited unexpectedly — check $LOG"
    fi
    sleep 1
done
[ "$READY" = "1" ] || fail "RPC did not come up in 180s — check $LOG"

# ----- 4. Run the staticcall tests -----
info "Running VECOP tests via eth_call against 0x20"
echo ""

python3 - <<'PY'
import json
import sys
import urllib.request

RPC = "http://localhost:8545"
VECOP_ADDR = "0x0000000000000000000000000000000000000020"

def call(name, op_byte, modulus, in_bit, lanes, expected):
    # Build calldata: header(96B) + 2*N lanes (4B each, big-endian)
    header  = b"\x00" * 31 + op_byte
    header += modulus.to_bytes(32, "big")
    header += in_bit.to_bytes(32, "big")
    data = b"".join(v.to_bytes(4, "big") for v in lanes)
    payload = "0x" + (header + data).hex()

    req = {
        "jsonrpc": "2.0",
        "method": "eth_call",
        "params": [{"to": VECOP_ADDR, "data": payload}, "latest"],
        "id": 1,
    }
    body = json.dumps(req).encode()
    r = urllib.request.Request(RPC, data=body,
                               headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(r, timeout=10) as resp:
        out = json.loads(resp.read())

    if "error" in out:
        print(f"  ✗ {name}: RPC error: {out['error']}")
        sys.exit(1)

    result_hex = out["result"]
    # Decode: expected output is 4*N bytes = N uint32 BE
    raw = bytes.fromhex(result_hex[2:])
    if len(raw) != 4 * len(expected):
        print(f"  ✗ {name}: output length {len(raw)} != expected {4 * len(expected)}")
        print(f"      raw: {result_hex}")
        sys.exit(1)
    got = [int.from_bytes(raw[i:i+4], "big") for i in range(0, len(raw), 4)]
    if got != expected:
        print(f"  ✗ {name}: got {got}, expected {expected}")
        sys.exit(1)
    print(f"  ✓ {name}: {got}")

# Test 1: ADD without modulus, N=4
# A=[1,2,3,4], B=[10,20,30,40] with inBit=2 → C=[11,22,33,44]
call("ADD  N=4, no mod",
     op_byte=b"+", modulus=0, in_bit=2,
     lanes=[1, 2, 3, 4, 10, 20, 30, 40],
     expected=[11, 22, 33, 44])

# Test 2: MUL mod q=12289 (Falcon prime), N=4
# A=[5,10,100,1000], B=[7,11,13,17] → C=[35,110,1300, 17000 % 12289 = 4711]
call("MUL  N=4, mod 12289 (Falcon q)",
     op_byte=b"*", modulus=12289, in_bit=2,
     lanes=[5, 10, 100, 1000, 7, 11, 13, 17],
     expected=[35, 110, 1300, 4711])

# Test 3: SUB with wrap, N=4, mod=7
# A=[1,0,0,0], B=[5,0,0,0] → C=[1-5 mod 7, 0, 0, 0] = [3,0,0,0]
call("SUB  N=4, mod 7 (wrap test)",
     op_byte=b"-", modulus=7, in_bit=2,
     lanes=[1, 0, 0, 0, 5, 0, 0, 0],
     expected=[3, 0, 0, 0])

print()
print("All VECOP staticcalls returned bit-exact expected outputs.")
PY

echo ""
ok "Smoke test passed"
echo ""

if [ "${KEEP_RUNNING:-0}" = "1" ]; then
    info "KEEP_RUNNING=1 — leaving ethrex up at $RPC (PID $ETHREX_PID)"
    info "  Kill it manually:  kill $ETHREX_PID"
    trap - EXIT  # disarm cleanup
fi
