#!/usr/bin/env bash
# =============================================================================
# diag_vecop.sh — Diagnose VECOP new stub at depth 1 and depth 2
# =============================================================================
set -euo pipefail
RPC="${1:-http://127.0.0.1:8555}"
echo "================================================="
echo " VECOP Diagnostic"
echo "================================================="

rpc() { curl -s -X POST "$RPC" -H "Content-Type: application/json" -d "$1"; }

# Wait for geth + indexing
ACCOUNT=""
for i in $(seq 1 40); do
    ACCOUNT=$(rpc '{"jsonrpc":"2.0","method":"eth_accounts","params":[],"id":1}' \
        | python3 -c "import sys,json; a=json.load(sys.stdin).get('result',[]); print(a[0] if a else '')" 2>/dev/null || true)
    [ -n "$ACCOUNT" ] && break; sleep 1
done
[ -z "$ACCOUNT" ] && { echo "ERROR: no dev account"; exit 1; }
echo " Account: $ACCOUNT"
for i in $(seq 1 30); do
    cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --value 0 "$ACCOUNT" &>/dev/null && break
    sleep 2
done
echo ""

# ── Step 1: old stub — depth 1 ────────────────────────────────────────────────
echo "-- Step 1: old 33-byte stub, depth-1 call --"
D1=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --create \
    "0x6021600c60003960216000f360e03560c03560a0356080356060356040356020356000354c60005260206000f3" \
    --json 2>&1) || true
A1=$(echo "$D1" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('contractAddress') or d.get('creates') or 'FAIL')" 2>/dev/null)
echo "   old stub: $A1"
CD="$(python3 -c "args=[0,32,0,2,2,0,0,0]; print('0x'+''.join(f'{v:064x}' for v in args))")"
R1=$(rpc "{\"jsonrpc\":\"2.0\",\"method\":\"eth_call\",\"params\":[{\"from\":\"$ACCOUNT\",\"to\":\"$A1\",\"data\":\"$CD\"},\"latest\"],\"id\":1}")
echo "$R1" | grep -q '"error"' && echo "   FAIL: $(echo "$R1" | python3 -c "import sys,json;print(json.load(sys.stdin)['error']['message'])" 2>/dev/null)" \
                                || echo "   PASS: 0x4c alive at depth 1"
echo ""

# ── Step 2: new 39-byte stub — depth 1 with real data ────────────────────────
echo "-- Step 2: new 39-byte stub, depth-1, ADD [1..4]+[10..40] --"
D2=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --create \
    "0x6027600c60003960276000f360203561010060003760e03560c03560a035608035606035600060203560004c506020356000f3" \
    --json 2>&1) || true
A2=$(echo "$D2" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('contractAddress') or d.get('creates') or 'FAIL')" 2>/dev/null)
echo "   new stub: $A2"

CODE=$(rpc "{\"jsonrpc\":\"2.0\",\"method\":\"eth_getCode\",\"params\":[\"$A2\",\"latest\"],\"id\":1}" \
    | python3 -c "import sys,json;print(json.load(sys.stdin).get('result','?'))" 2>/dev/null)
echo "   code: $CODE"
EXPECTED_CODE="0x60203561010060003760e03560c03560a035608035606035600060203560004c506020356000f3"
[ "${CODE,,}" = "${EXPECTED_CODE,,}" ] && echo "   runtime: MATCH" || echo "   runtime: MISMATCH (got $CODE)"

CD2=$(python3 -c "
import struct
args=[0,32,0,2,2,0,0,0]
a=b''.join(v.to_bytes(32,'big') for v in args)
d=b''.join(struct.pack('<I',v) for v in [1,2,3,4,10,20,30,40])
print('0x'+(a+d).hex())
")
R2=$(rpc "{\"jsonrpc\":\"2.0\",\"method\":\"eth_call\",\"params\":[{\"from\":\"$ACCOUNT\",\"to\":\"$A2\",\"data\":\"$CD2\"},\"latest\"],\"id\":1}")
echo "   response: $R2"
EXPECTED_DATA="0x0b00000016000000210000002c0000000a000000140000001e00000028000000"
if echo "$R2" | grep -q '"error"'; then
    MSG=$(echo "$R2" | python3 -c "import sys,json;print(json.load(sys.stdin)['error']['message'])" 2>/dev/null)
    echo "   FAIL at depth 1: $MSG"
else
    GOT=$(echo "$R2" | python3 -c "import sys,json;print(json.load(sys.stdin).get('result','?'))" 2>/dev/null)
    echo "   got     : $GOT"
    echo "   expected: $EXPECTED_DATA"
    [ "${GOT,,}" = "${EXPECTED_DATA,,}" ] && echo "   PASS: correct result" || echo "   PASS (no error) but wrong result"
fi
echo ""

# ── Step 3: depth-2 test via a tiny wrapper ───────────────────────────────────
echo "-- Step 3: depth-2 — wrapper contract calls new stub --"
# Wrapper initcode built by python — deploys a contract that:
#   - reads stub address from calldata[0..31]
#   - builds 288-byte calldata in memory
#   - calls stub via CALL
#   - returns returndata (32 bytes) or reverts
WRAPPER_IC=$(python3 << 'PYEOF'
import struct

def p1(v): return bytes([0x60, v&0xff])
def p2(v): return bytes([0x61,(v>>8)&0xff,v&0xff])
def p32(v): return bytes([0x7f])+v.to_bytes(32,'big')
MSTORE=0x52; CALLDATALOAD=0x35; CALL=0xf1; GAS=0x5a
RETURNDATACOPY=0x3e; RETURN=0xf3; REVERT=0xfd
ISZERO=0x15; JUMPI=0x57; JUMPDEST=0x5b; POP=0x50

# Args: inOff=0,inLen=32,outOff=0,inBit=2,outBit=2,side=0,op=0,mod=0
# Data: [1,2,3,4,10,20,30,40] LE
args=[0,32,0,2,2,0,0,0]
data_bytes=b''.join(struct.pack('<I',v) for v in [1,2,3,4,10,20,30,40])

code=bytearray()
# Get stub addr from calldata[0] -> stack:[stubAddr]
code+=p1(0)+bytes([CALLDATALOAD])

# Write args to mem[0x100..0x1ff]
for i,v in enumerate(args):
    code+=p32(v)+p2(0x100+i*32)+bytes([MSTORE])

# Write data to mem[0x200..0x21f]
code+=p32(int.from_bytes(data_bytes,'big'))+p2(0x200)+bytes([MSTORE])

# CALL: stack must be [gas, addr, val, argsOff, argsLen, retOff, retLen]
# We push in REVERSE (retLen first = deepest):
code+=p1(32)      # retLen=32
code+=p1(0)       # retOff=0
code+=p2(288)     # argsLen=288
code+=p2(0x100)   # argsOff=0x100
code+=p1(0)       # val=0
# stubAddr is under 5 items -> DUP6
code+=bytes([0x85]) # DUP6
code+=bytes([GAS])
code+=bytes([CALL])
# stack: [success, retLen=32, retOff=0, 288, 0x100, 0, stubAddr]

# if iszero(success) -> revert
# We'll compute jump target after building the rest
success_check_pos = len(code)
code+=bytes([ISZERO])
code+=p2(0)          # placeholder for jump target
code+=bytes([JUMPI])

# success: result already in mem[0..31]
code+=p1(32)
code+=p1(0)
code+=bytes([RETURN])

# revert target:
revert_pos = len(code)
code+=bytes([JUMPDEST])
code+=p1(0)+p1(0)+bytes([REVERT])

# Fix jump target (placeholder is at success_check_pos+2, 2 bytes)
code[success_check_pos+2] = (revert_pos >> 8) & 0xff
code[success_check_pos+3] = revert_pos & 0xff

runtime=bytes(code)
rlen=len(runtime)
# initcode: PUSH1 rlen, PUSH1 12, PUSH1 0, CODECOPY, PUSH1 rlen, PUSH1 0, RETURN
prefix=bytes([0x60,rlen, 0x60,12, 0x60,0, 0x39, 0x60,rlen, 0x60,0, 0xf3])
print((prefix+runtime).hex())
PYEOF
)
echo "   wrapper initcode: ${WRAPPER_IC:0:40}... (${#WRAPPER_IC} hex chars)"

DW=$(cast send --rpc-url "$RPC" --from "$ACCOUNT" --unlocked --create \
    "0x${WRAPPER_IC}" --json 2>&1) || true
AW=$(echo "$DW" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('contractAddress') or d.get('creates') or 'FAIL')" 2>/dev/null)
echo "   wrapper: $AW"

if [ "$AW" != "FAIL" ]; then
    STUB_ARG=$(python3 -c "print('0x'+'${A2#0x}'.zfill(64))")
    RW=$(rpc "{\"jsonrpc\":\"2.0\",\"method\":\"eth_call\",\"params\":[{\"from\":\"$ACCOUNT\",\"to\":\"$AW\",\"data\":\"$STUB_ARG\"},\"latest\"],\"id\":1}")
    echo "   depth-2 response: $RW"
    if echo "$RW" | grep -q '"error"'; then
        MSG=$(echo "$RW" | python3 -c "import sys,json;print(json.load(sys.stdin)['error']['message'])" 2>/dev/null)
        echo "   FAIL at depth 2: $MSG"
        echo "   >>> VECOP blocked in sub-call context"
    else
        GOT=$(echo "$RW" | python3 -c "import sys,json;print(json.load(sys.stdin).get('result','?'))" 2>/dev/null)
        echo "   got:      $GOT"
        echo "   expected: $EXPECTED_DATA"
        [ "${GOT,,}" = "${EXPECTED_DATA:-0x0b00000016000000210000002c0000000a000000140000001e00000028000000}" ] \
            && echo "   PASS: VECOP works at depth 2" \
            || echo "   PASS (no error) but result mismatch"
    fi
fi
echo ""
echo "================================================="
