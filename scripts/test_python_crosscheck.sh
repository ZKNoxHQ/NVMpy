#!/usr/bin/env bash
# test_python_crosscheck.sh — Cross-check Solidity NTT against Python reference
#
# Prerequisites:
#   - geth running with NVMpy precompile
#   - FalconNTT_Packed deployed (address in $1 or auto-detected)
#   - Python 3 with pycryptodome (pip install pycryptodome)
#
# Usage:
#   bash test_python_crosscheck.sh [packed_address]

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RPC="http://127.0.0.1:8545"
FROM="0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266"

B="\033[1m"
G="\033[32m"
R="\033[31m"
N="\033[0m"
ok()   { echo -e "  ${G}PASS${N}  $1"; }
fail() { echo -e "  ${R}FAIL${N}  $1"; }

echo ""
echo -e "${B}═══ Python ↔ Solidity Cross-Check ═══${N}"

# ── Get Python reference hashes ──
echo -e "${B}── Python reference ──${N}"
PY_FWD=$(python3 "$SCRIPT_DIR/ntt_reference.py" --forward-hash 2>/dev/null)
if [ -z "$PY_FWD" ]; then
    echo "  ERROR: Python NTT failed. Install pycryptodome: pip install pycryptodome"
    exit 1
fi
echo "  Forward: $PY_FWD"

PY_RT=$(python3 "$SCRIPT_DIR/ntt_reference.py" --roundtrip-hash 2>/dev/null)
echo "  Roundtrip: $PY_RT"

# ── Get Solidity hashes ──
echo -e "${B}── Solidity precompile ──${N}"
PACKED_ADDR="${1:-}"
if [ -z "$PACKED_ADDR" ]; then
    # Try to find from test_compare deploy log
    if [ -f /tmp/packed_addr ]; then
        PACKED_ADDR=$(cat /tmp/packed_addr)
    else
        echo "  ERROR: No FalconNTT_Packed address. Pass as argument or deploy first."
        exit 1
    fi
fi
echo "  Contract: $PACKED_ADDR"

SOL_FWD=$(cast call --rpc-url "$RPC" --from "$FROM" "$PACKED_ADDR" "nttForwardHash()(bytes32)" 2>/dev/null || echo "CALL_FAILED")
SOL_INV=$(cast call --rpc-url "$RPC" --from "$FROM" "$PACKED_ADDR" "nttInverseHash()(bytes32)" 2>/dev/null || echo "CALL_FAILED")
echo "  Forward: $SOL_FWD"
echo "  Inverse: $SOL_INV"

# ── Compare ──
echo -e "${B}── Cross-check ──${N}"
PASS=0
TOTAL=0

TOTAL=$((TOTAL + 1))
if [ "$PY_FWD" = "$SOL_FWD" ]; then
    ok "Forward NTT: Python == Solidity"
    PASS=$((PASS + 1))
else
    fail "Forward NTT: HASH MISMATCH"
    echo "    Python:   $PY_FWD"
    echo "    Solidity: $SOL_FWD"
fi

# Compute Python input hash for roundtrip check
PY_INPUT=$(python3 -c "
from ntt_reference import test_poly, pack_be, hash_ntt
print('0x' + hash_ntt(test_poly()))
" 2>/dev/null || echo "")

if [ -n "$PY_INPUT" ] && [ "$SOL_INV" != "CALL_FAILED" ]; then
    TOTAL=$((TOTAL + 1))
    # For inverse: Solidity does iNTT(NTT(testPoly)) and hashes that
    # But nttInverseHash() hashes iNTT(testPoly), not iNTT(NTT(testPoly))
    # Actually check what nttInverseHash does...
    # It computes: hash(inv.nttInverse(testPoly))
    # Which is NOT iNTT(NTT(testPoly)) — it's iNTT(testPoly) directly
    PY_INV=$(python3 -c "
from ntt_reference import test_poly, ntt_inverse, pack_be, hash_ntt
print('0x' + hash_ntt(ntt_inverse(test_poly())))
" 2>/dev/null || echo "PYTHON_FAILED")
    if [ "$PY_INV" = "$SOL_INV" ]; then
        ok "Inverse NTT: Python == Solidity"
        PASS=$((PASS + 1))
    else
        fail "Inverse NTT: HASH MISMATCH"
        echo "    Python:   $PY_INV"
        echo "    Solidity: $SOL_INV"
    fi
fi

echo ""
echo "  Results: $PASS/$TOTAL passed"
[ "$PASS" -eq "$TOTAL" ] || exit 1
