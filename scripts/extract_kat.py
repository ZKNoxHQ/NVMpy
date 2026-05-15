#!/usr/bin/env python3
"""
Extract Dilithium KAT data from the test source file.

v2: produces TWO formats:
  - pubkey_data.hex        (legacy abi.encode for baseline, ~22 KB)
  - pubkey_packed.hex      (raw packed for NVMpy v2, 20544 B)

Pubkey packed format (raw concatenation):
  [0..16384)     aHat packed (16 polys × 1024 bytes each, uint32 BE)
  [16384..16448) tr (64 bytes)
  [16448..20544) t1 packed (4 polys × 1024 bytes each, uint32 BE)

Usage: python3 extract_kat.py <test_source.sol> <out_dir>
"""
import re
import sys
import struct
from pathlib import Path
from eth_abi import encode

def parse_test_source(path):
    src = Path(path).read_text()
    aHat = [[[0] * 32 for _ in range(4)] for _ in range(4)]
    for m in re.finditer(r"aHat\[(\d+)\]\[(\d+)\]\[(\d+)\]\s*=\s*uint256\(\s*(0x[0-9a-fA-F]+)\s*\);", src):
        i, j, k, val = int(m.group(1)), int(m.group(2)), int(m.group(3)), int(m.group(4), 16)
        aHat[i][j][k] = val
    
    t1 = [[0] * 32 for _ in range(4)]
    for m in re.finditer(r"t1\[(\d+)\]\[(\d+)\]\s*=\s*uint256\(\s*(0x[0-9a-fA-F]+)\s*\);", src):
        i, k, val = int(m.group(1)), int(m.group(2)), int(m.group(3), 16)
        t1[i][k] = val
    
    tr_m = re.search(r'bytes\s+memory\s+tr\s*=\s*hex"([0-9a-fA-F]+)"', src) \
        or re.search(r'\btr\s*=\s*hex"([0-9a-fA-F]+)"', src)
    tr = bytes.fromhex(tr_m.group(1)) if tr_m else b""
    
    sig_m = re.search(r'bytes\s+memory\s+(?:sig|hex_sig)\s*=\s*hex"([0-9a-fA-F]+)"', src)
    sig = bytes.fromhex(sig_m.group(1)) if sig_m else b""
    
    msg_m = re.search(r'bytes\s+memory\s+(?:msgs|msgs_local)\s*=\s*hex"([0-9a-fA-F]+)"', src)
    msg = bytes.fromhex(msg_m.group(1)) if msg_m else b""
    
    return aHat, tr, t1, sig, msg

def expand_compact_to_packed_bytes(compact_poly):
    """
    Expand a compact polynomial (32 uint256, each containing 8 × uint32 BE)
    into 1024 bytes of packed uint32 BE.
    
    Same expansion that expandMat/expandVec do on-chain, but offline.
    """
    out = bytearray(1024)
    for m in range(32):
        word = compact_poly[m]
        for k in range(8):
            # Coeff k of word m, big-endian within the uint256.
            shift = k * 32
            coeff = (word >> shift) & 0xFFFFFFFF
            # Place at byte offset (m*8 + k) * 4
            byte_off = (m * 8 + k) * 4
            struct.pack_into('>I', out, byte_off, coeff)
    return bytes(out)

def main():
    if len(sys.argv) != 3:
        print(f"Usage: {sys.argv[0]} <test_source.sol> <out_dir>")
        sys.exit(1)
    
    test_src = sys.argv[1]
    out_dir = Path(sys.argv[2])
    out_dir.mkdir(parents=True, exist_ok=True)
    
    aHat, tr, t1, sig, msg = parse_test_source(test_src)
    
    nz_aHat = sum(1 for i in range(4) for j in range(4) for k in range(32) if aHat[i][j][k] != 0)
    nz_t1   = sum(1 for i in range(4) for k in range(32) if t1[i][k] != 0)
    print(f"Parsed: aHat={nz_aHat}/512 compact, t1={nz_t1}/128 compact", file=sys.stderr)
    print(f"tr={len(tr)}B, sig={len(sig)}B, msg={len(msg)}B", file=sys.stderr)
    
    # ── Format 1: legacy (for baseline) ────────────────────────────────────
    aHat_encoded = encode(['uint256[][][]'], [aHat])
    t1_encoded   = encode(['uint256[][]'],   [t1])
    publicKeyData_legacy = encode(['bytes', 'bytes', 'bytes'], [aHat_encoded, tr, t1_encoded])
    
    (out_dir / "pubkey_data.hex").write_text("0x" + publicKeyData_legacy.hex() + "\n")
    print(f"Wrote legacy pubkey_data.hex ({len(publicKeyData_legacy)}B)", file=sys.stderr)
    
    # ── Format 2: packed (for NVMpy v2) ────────────────────────────────────
    # Pre-expand aHat: 4x4 polys × 1024 bytes = 16384 bytes
    aHat_packed = bytearray(16384)
    for i in range(4):
        for j in range(4):
            poly_bytes = expand_compact_to_packed_bytes(aHat[i][j])
            offset = (i * 4 + j) * 1024
            aHat_packed[offset:offset + 1024] = poly_bytes
    
    # Pre-expand t1: 4 polys × 1024 bytes = 4096 bytes
    t1_packed = bytearray(4096)
    for i in range(4):
        poly_bytes = expand_compact_to_packed_bytes(t1[i])
        t1_packed[i * 1024:(i + 1) * 1024] = poly_bytes
    
    publicKeyData_packed = bytes(aHat_packed) + tr + bytes(t1_packed)
    assert len(publicKeyData_packed) == 20544, f"bad packed len {len(publicKeyData_packed)}"
    
    (out_dir / "pubkey_packed.hex").write_text("0x" + publicKeyData_packed.hex() + "\n")
    print(f"Wrote packed pubkey_packed.hex (20544B)", file=sys.stderr)
    
    # ── sig + msg (unchanged) ──────────────────────────────────────────────
    (out_dir / "sig.hex").write_text("0x" + sig.hex() + "\n")
    (out_dir / "msg.hex").write_text("0x" + msg.hex() + "\n")
    print(f"Wrote sig.hex + msg.hex", file=sys.stderr)

if __name__ == "__main__":
    main()
