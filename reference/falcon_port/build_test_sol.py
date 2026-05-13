#!/usr/bin/env python3
"""Build ZKNOX_ethfalcon_NVMpy test contract.

The test is a standalone Solidity contract with no forge-std dependency:
  - external view methods returning bool, one per test case.
  - require() inside for failure signaling; all pass -> returns true.
This matches the pattern of FalconNTT_Packed.sol so the same `cast call`
harness (test_compare.sh) can run these against a geth node patched
with the VECOP precompile.
"""
import os, json, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

with open(os.path.join(HERE, "test_vectors_all.json")) as f:
    vectors = json.load(f)

sys.path.insert(0, HERE)
from falcon_test_vectors import (
    f_12289_512, g_ntt_12289_512, f_mul_g_12289_512,
)


def compact_512(arr):
    """Pack 512 uint16 (values < q=12289) into 32 uint256 words, 16 coeffs per word."""
    out = [0] * 32
    for i in range(512):
        word_idx = i // 16
        bit_shift = (i % 16) * 16
        out[word_idx] |= (arr[i] & 0xFFFF) << bit_shift
    return out


f_compact = compact_512(f_12289_512)
g_ntt_compact = compact_512(g_ntt_12289_512)
f_mul_g_compact = compact_512(f_mul_g_12289_512)


def fmt_array(values, indent="        ", per_line=4):
    lines = []
    for i in range(0, len(values), per_line):
        chunk = ", ".join(str(v) for v in values[i:i+per_line])
        lines.append(indent + chunk)
    return ",\n".join(lines)


header = """// SPDX-License-Identifier: MIT
// Copyright (C) 2025-2026 - ZKNOX
pragma solidity ^0.8.25;

import "../src/ZKNOX_ethfalcon_NVMpy.sol";

// Cross-check harness for the NVMpy-accelerated ethfalcon verifier.
// Each test function is `external view returns (bool)` and reverts on
// failure via require(). This pattern matches FalconNTT_Packed.sol
// so the same `cast call` harness (test_compare.sh) can run these.
// Expected to PASS against a geth patched with the VECOP precompile at 0x20.
contract ZKNOX_ethfalcon_NVMpy_Test {
    ZKNOX_ethfalcon_NVMpy public immutable falcon;

    constructor() {
        falcon = new ZKNOX_ethfalcon_NVMpy();
    }

"""

body = ""
for vec in vectors:
    n = vec['n']
    pkc = vec['pkc']
    s2 = vec['s2']
    msg_hex = vec['msg_hex']
    salt_hex = vec['salt_hex']

    body += f"""    function testVector{n}() external view returns (bool) {{
        // forgefmt: disable-next-line
        uint256[32] memory tmp_pkc = [
{fmt_array(pkc)}
        ];
        uint256[] memory pkc = new uint256[](32);
        for (uint256 i = 0; i < 32; i++) pkc[i] = tmp_pkc[i];

        // forgefmt: disable-next-line
        uint256[32] memory tmp_s2 = [
{fmt_array(s2)}
        ];
        uint256[] memory s2 = new uint256[](32);
        for (uint256 i = 0; i < 32; i++) s2[i] = tmp_s2[i];

        bytes memory msgh = hex"{msg_hex}";
        bytes memory salt = hex"{salt_hex}";

        bool ok = falcon.verify(msgh, salt, s2, pkc);
        require(ok, "testVector{n}: verify returned false");
        return true;
    }}

"""

# HALFMUL cross-check (against NTT.t.sol vectors)
body += f"""    // Cross-check the HALFMUL chain against NTT.t.sol vectors.
    // NVMpy_HALFMUL(f, g_ntt) must equal Compact(f *_negacyclic g).
    function testHALFMUL() external view returns (bool) {{
        // forgefmt: disable-next-line
        uint256[32] memory tmp_f = [
{fmt_array(f_compact)}
        ];
        // forgefmt: disable-next-line
        uint256[32] memory tmp_g_ntt = [
{fmt_array(g_ntt_compact)}
        ];
        // forgefmt: disable-next-line
        uint256[32] memory tmp_expected = [
{fmt_array(f_mul_g_compact)}
        ];
        uint256[] memory fc = new uint256[](32);
        uint256[] memory gc = new uint256[](32);
        for (uint256 i = 0; i < 32; i++) {{
            fc[i] = tmp_f[i];
            gc[i] = tmp_g_ntt[i];
        }}

        uint256[] memory res = _nvmpy_half_mul_compact(
            fc, gc, falcon.nttFwd(), falcon.nttInv()
        );

        for (uint256 i = 0; i < 32; i++) {{
            require(res[i] == tmp_expected[i], "HALFMUL word mismatch");
        }}
        return true;
    }}

    // Run all tests in one call; reverts on the first failure.
    function testAll() external view returns (bool) {{
        require(this.testVector0(),  "testVector0");
        require(this.testVector1(),  "testVector1");
        require(this.testVector2(),  "testVector2");
        require(this.testVector3(),  "testVector3");
        require(this.testVector4(),  "testVector4");
        require(this.testHALFMUL(),  "testHALFMUL");
        return true;
    }}
}}
"""

content = header + body
out_path = os.path.join(ROOT, "solidity/test/ZKNOX_ethfalcon_NVMpy.t.sol")
with open(out_path, "w") as f:
    f.write(content)
print(f"Wrote {out_path} ({len(content)} bytes)")
n_tests = content.count("function test")
print(f"  {n_tests} test functions")
