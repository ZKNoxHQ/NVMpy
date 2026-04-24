"""
High-fidelity Python simulation of the NVMpy Solidity contracts
FalconNTT_Fwd and FalconNTT_Inv, using the REGENERATED falcon-twiddles blobs.

Models the exact op sequence (REPEAT + MUL + ADD + SUB + STACK) and uses the
same layer offset/size/rK tables as the Solidity code.

If this passes for the falcon test vectors, then modifying the TWIDDLES and
INV_TWIDDLES hex constants in the .sol files should produce matching on-chain
behavior — the structural code doesn't need to change.
"""
import os, sys, struct
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.dirname(HERE))

import importlib.util
spec = importlib.util.spec_from_file_location("ntt_reference", os.path.join(
    os.path.dirname(HERE), "ntt_reference.py"))
ntt_ref = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ntt_ref)

from falcon_test_vectors import (
    f_12289_512, g_12289_512,
    f_ntt_12289_512, g_ntt_12289_512,
    f_ntt_mul_g_ntt_12289_512, f_mul_g_12289_512,
)

Q = 12289
N = 512
N_INV = 12265

# ── Forward layout (matches FalconNTT_Fwd.sol packed constants) ──
FW_TW_OFFSETS = [0, 32, 64, 96, 160, 288, 544, 1056, 2080]   # bytes
FW_TW_SIZES   = [32, 32, 32, 64, 128, 256, 512, 1024, 2048]  # bytes
FW_REPEAT_K   = [2, 4, 8, 16, 32, 64, 128, 256, 512]

# ── Inverse layout (matches FalconNTT_Inv.sol packed constants) ──
INV_TW_OFFSETS = [0, 2048, 3072, 3584, 3840, 3968, 4032, 4064, 4096]
INV_TW_SIZES   = [2048, 1024, 512, 256, 128, 64, 32, 32, 32]
INV_REPEAT_K   = [512, 256, 128, 64, 32, 16, 8, 4, 2]


def decode_layer(blob, offset, size):
    u32_count = size // 4
    return list(struct.unpack(f'>{u32_count}I', blob[offset:offset+size]))


def ntt_fwd_sim(a, tw_blob):
    """Forward NTT simulation, mirrors FalconNTT_Fwd.sol _nttFwdPacked."""
    data = list(a)
    for layer in range(9):
        s = 8 - layer
        K = FW_REPEAT_K[layer]

        src_all = decode_layer(tw_blob, FW_TW_OFFSETS[layer], FW_TW_SIZES[layer])
        # REPEAT reads the first K source values (padding ignored)
        # Output to 512 positions
        # Match NVMpy semantics: op_repeat pads the source to 2N and gathers by inBit=9
        # The source is [v0, v1, ..., vK-1] followed by zeros
        # When expanded to 512 with rK=K: output[j] = src[(j*K)//512]
        source_padded = src_all + [0] * (N * 2 - len(src_all))
        twiddles = ntt_ref.op_repeat(source_padded, K, 9)

        products = ntt_ref.op_mul(data + twiddles, Q, 9)
        sums = ntt_ref.op_add(products, Q, s)
        diffs = ntt_ref.op_sub(products, Q, s)

        if s == 8:
            # OPT 3: STACK is identity at s=8
            data = sums + diffs
        else:
            block = 1 << s
            data = ntt_ref.op_stack(ntt_ref.pad2n(sums + diffs), 2, block, 9)
    return data


def ntt_inv_sim(a, tw_blob):
    """Inverse NTT simulation, mirrors FalconNTT_Inv.sol _nttInvPacked."""
    data = list(a)
    for s in range(9):
        K = INV_REPEAT_K[s]

        sums = ntt_ref.op_add(data, Q, s)
        diffs = ntt_ref.op_sub(data, Q, s)

        if s == 8:
            # OPT 3: STACK is identity, and OPT 2: fused inv-twiddles
            merged = sums + diffs
            # Inline fused twiddles: [N_INV, (N_INV * PSI_INV_REV[1]) mod Q]
            # For falcon: PSI_INV_REV[1] = 1479, fused = 12265*1479 mod 12289 = 1371
            fused_T = (N_INV * 1479) % Q
            assert fused_T == 1371, f"fused_T = {fused_T}"
            fused_src = [N_INV, fused_T]
            inv_tw = ntt_ref.op_repeat(ntt_ref.pad2n(fused_src + [0]*(N - 2)), 2, 9)
            data = ntt_ref.op_mul(merged + inv_tw, Q, 9)
        else:
            block = 1 << s
            merged = ntt_ref.op_stack(ntt_ref.pad2n(sums + diffs), 2, block, 9)
            src_all = decode_layer(tw_blob, INV_TW_OFFSETS[s], INV_TW_SIZES[s])
            source_padded = src_all + [0] * (N * 2 - len(src_all))
            inv_tw = ntt_ref.op_repeat(source_padded, K, 9)
            data = ntt_ref.op_mul(merged + inv_tw, Q, 9)
    # NOTE: no post-loop scaling because OPT 2 fused it into s=8
    return data


def run():
    with open(os.path.join(HERE, "falcon_twiddles_fwd.hex")) as f:
        fw_blob = bytes.fromhex(f.read().strip())
    with open(os.path.join(HERE, "falcon_twiddles_inv.hex")) as f:
        inv_blob = bytes.fromhex(f.read().strip())

    print("── Solidity-pipeline sim with regenerated falcon twiddles ──\n")

    # 1. Forward on f and g
    out_f = ntt_fwd_sim(f_12289_512, fw_blob)
    s1 = (out_f == f_ntt_12289_512)
    print(f"  [1] sim_fwd(f) == f_ntt              →  {'PASS' if s1 else 'FAIL'}")
    if not s1:
        for i, (a, b) in enumerate(zip(out_f, f_ntt_12289_512)):
            if a != b:
                print(f"      diff at i={i}: got {a}, want {b}")
                break

    out_g = ntt_fwd_sim(g_12289_512, fw_blob)
    s2 = (out_g == g_ntt_12289_512)
    print(f"  [2] sim_fwd(g) == g_ntt              →  {'PASS' if s2 else 'FAIL'}")

    # 2. Inverse on the product
    out_inv = ntt_inv_sim(f_ntt_mul_g_ntt_12289_512, inv_blob)
    s3 = (out_inv == f_mul_g_12289_512)
    print(f"  [3] sim_inv(prod) == f_mul_g         →  {'PASS' if s3 else 'FAIL'}")
    if not s3:
        for i, (a, b) in enumerate(zip(out_inv, f_mul_g_12289_512)):
            if a != b:
                print(f"      diff at i={i}: got {a}, want {b}")
                break

    # 3. Full cycle
    rt = ntt_inv_sim(ntt_fwd_sim(f_12289_512, fw_blob), inv_blob)
    s4 = (rt == f_12289_512)
    print(f"  [4] sim_inv(sim_fwd(f)) == f         →  {'PASS' if s4 else 'FAIL'}")

    # 4. HALFMUL chain
    fw_f = ntt_fwd_sim(f_12289_512, fw_blob)
    fw_g = ntt_fwd_sim(g_12289_512, fw_blob)
    prod = [(a * b) % Q for a, b in zip(fw_f, fw_g)]
    fmg = ntt_inv_sim(prod, inv_blob)
    s5 = (fmg == f_mul_g_12289_512)
    print(f"  [5] sim HALFMUL(f, g) == f*g         →  {'PASS' if s5 else 'FAIL'}")

    all_ok = all([s1, s2, s3, s4, s5])
    print(f"\n  ── {'Solidity-pipeline equivalent PASSES' if all_ok else 'FAIL'} ──")
    return all_ok


if __name__ == "__main__":
    ok = run()
    sys.exit(0 if ok else 1)
