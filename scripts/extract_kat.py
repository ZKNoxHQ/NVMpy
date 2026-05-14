#!/usr/bin/env python3
"""
Extract Dilithium KAT data from the test source file. Uses eth_abi for correct
ABI encoding (replaces the manual encoder of v1 that was buggy).

Outputs:
  - pubkey_data.hex : abi.encode(abi.encode(aHat), tr, abi.encode(t1))
  - sig.hex
  - msg.hex

Usage: python3 extract_kat.py <test_source.sol> <out_dir>
"""
import re
import sys
from pathlib import Path
from eth_abi import encode

def parse_test_source(path):
    src = Path(path).read_text()
    
    # aHat[i][j][k] = uint256(0x...);
    aHat = [[[0] * 32 for _ in range(4)] for _ in range(4)]
    for m in re.finditer(r"aHat\[(\d+)\]\[(\d+)\]\[(\d+)\]\s*=\s*uint256\(\s*(0x[0-9a-fA-F]+)\s*\);", src):
        i, j, k, val = int(m.group(1)), int(m.group(2)), int(m.group(3)), int(m.group(4), 16)
        aHat[i][j][k] = val
    
    # t1[i][k] = uint256(0x...);
    t1 = [[0] * 32 for _ in range(4)]
    for m in re.finditer(r"t1\[(\d+)\]\[(\d+)\]\s*=\s*uint256\(\s*(0x[0-9a-fA-F]+)\s*\);", src):
        i, k, val = int(m.group(1)), int(m.group(2)), int(m.group(3), 16)
        t1[i][k] = val
    
    # tr / sig / msgs as hex"..."
    tr_match = re.search(r'bytes\s+memory\s+tr\s*=\s*hex"([0-9a-fA-F]+)"', src) \
            or re.search(r'\btr\s*=\s*hex"([0-9a-fA-F]+)"', src)
    tr = bytes.fromhex(tr_match.group(1)) if tr_match else b""
    
    sig_match = re.search(r'bytes\s+memory\s+(?:sig|hex_sig)\s*=\s*hex"([0-9a-fA-F]+)"', src)
    sig = bytes.fromhex(sig_match.group(1)) if sig_match else b""
    
    msg_match = re.search(r'bytes\s+memory\s+(?:msgs|msgs_local)\s*=\s*hex"([0-9a-fA-F]+)"', src)
    msg = bytes.fromhex(msg_match.group(1)) if msg_match else b""
    
    return aHat, tr, t1, sig, msg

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
    print(f"Parsed: aHat={nz_aHat}/512 non-zero, t1={nz_t1}/128 non-zero", file=sys.stderr)
    print(f"tr={len(tr)}B, sig={len(sig)}B, msg={len(msg)}B", file=sys.stderr)
    
    # Use eth_abi (matches Solidity abi.encode exactly)
    aHat_encoded = encode(['uint256[][][]'], [aHat])
    t1_encoded   = encode(['uint256[][]'], [t1])
    
    # publicKeyData = abi.encode(bytes, bytes, bytes) of the 3 inner-encoded blobs
    publicKeyData = encode(['bytes', 'bytes', 'bytes'], [aHat_encoded, tr, t1_encoded])
    
    print(f"publicKeyData={len(publicKeyData)}B (aHat_enc={len(aHat_encoded)}B, t1_enc={len(t1_encoded)}B)", file=sys.stderr)
    
    (out_dir / "pubkey_data.hex").write_text("0x" + publicKeyData.hex() + "\n")
    (out_dir / "sig.hex").write_text("0x" + sig.hex() + "\n")
    (out_dir / "msg.hex").write_text("0x" + msg.hex() + "\n")
    
    print(f"Wrote {out_dir}/pubkey_data.hex", file=sys.stderr)
    print(f"Wrote {out_dir}/sig.hex", file=sys.stderr)
    print(f"Wrote {out_dir}/msg.hex", file=sys.stderr)

if __name__ == "__main__":
    main()
