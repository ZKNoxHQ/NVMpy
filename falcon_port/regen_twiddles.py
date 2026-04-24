"""
Regenerate NVMpy's TWIDDLES and INV_TWIDDLES hex constants using falcon's
psi_rev / psi_inv_rev tables, so that the NVMpy NTT produces output bit-exact
with falcon's stateless ZKNOX_NTTFW / ZKNOX_NTTINV.

NVMpy layout convention (from decoding the existing tables):
  For layer l (l = 0..8), m = 2^l butterflies at this level.
  Source values: [1, T_0, 1, T_1, ..., 1, T_{m-1}]   (2m uint32 values = 8m bytes)
  where T_i = psi_rev[m + i].
  REPEAT factor K = 2m, expanding the source to 512 positions.

Offset table (how the 9 layers are packed in TWIDDLES, accessing by tw_off/tw_bytes):
  layer 0: off=0    bytes=32    (  8 u32)   — uses 1 twiddle, padded to 8
  layer 1: off=32   bytes=32    (  8 u32)   — uses 2 twiddles, padded to 8
  layer 2: off=64   bytes=32    (  8 u32)   — uses 4 twiddles
  layer 3: off=96   bytes=64    ( 16 u32)   — uses 8 twiddles
  layer 4: off=160  bytes=128   ( 32 u32)   — uses 16 twiddles
  layer 5: off=288  bytes=256   ( 64 u32)   — uses 32 twiddles
  layer 6: off=544  bytes=512   (128 u32)   — uses 64 twiddles
  layer 7: off=1056 bytes=1024  (256 u32)   — uses 128 twiddles
  layer 8: off=2080 bytes=2048  (512 u32)   — uses 256 twiddles

  Total = 2080 + 2048 = 4128 bytes
"""
import sys
sys.path.insert(0, '/home/claude/falcon_crosscheck')
from falcon_psi_tables import PSI_REV, PSI_INV_REV

Q = 12289
N = 512

def build_layer_source(psi_table, layer):
    """Return the list of uint32 values for this layer's SOURCE (pre-REPEAT)."""
    m = 1 << layer
    # [1, T_0, 1, T_1, ..., 1, T_{m-1}]
    values = []
    for i in range(m):
        values.append(1)
        values.append(psi_table[m + i])
    return values

def pack_twiddles(psi_table):
    """Build the full TWIDDLES bytes blob for all 9 layers."""
    # Layout: concatenated layer-source tables, each at a fixed offset.
    # For layers 0, 1, 2: the source has 2m values but the table slot is 8 u32 (= 32 bytes),
    # so we pad with zeros.
    # For layers 3..8: the source has 2m values which == slot size.
    slots = []
    slot_offsets_bytes = [0, 32, 64, 96, 160, 288, 544, 1056, 2080]
    slot_sizes_bytes   = [32, 32, 32, 64, 128, 256, 512, 1024, 2048]
    for layer in range(9):
        src = build_layer_source(psi_table, layer)
        src_bytes_needed = len(src) * 4
        slot_bytes = slot_sizes_bytes[layer]
        assert src_bytes_needed <= slot_bytes, f"layer {layer}: src={src_bytes_needed}, slot={slot_bytes}"
        # Pad with zeros to slot size
        pad_u32_count = (slot_bytes - src_bytes_needed) // 4
        padded = src + [0] * pad_u32_count
        slots.append(padded)
    
    # Verify offsets match
    cumulative = 0
    for layer, (off, size) in enumerate(zip(slot_offsets_bytes, slot_sizes_bytes)):
        assert cumulative == off, f"layer {layer}: expected off={off}, got cumulative={cumulative}"
        cumulative += size
    print(f"  Total bytes: {cumulative} (expected 4128)")
    
    # Pack all slots into one byte sequence
    import struct
    blob = b""
    for slot in slots:
        for v in slot:
            blob += struct.pack('>I', v)
    return blob

def to_hex_literal(blob):
    return blob.hex()

# Forward: use PSI_REV
print("Building forward TWIDDLES blob (using falcon's psi_rev table):")
fw_blob = pack_twiddles(PSI_REV)
fw_hex = to_hex_literal(fw_blob)
print(f"  First 64 hex chars: {fw_hex[:64]}")
print(f"  Total length: {len(fw_hex)} chars = {len(fw_blob)} bytes")

# Inverse: use PSI_INV_REV
print("\nBuilding inverse INV_TWIDDLES blob (using falcon's psi_inv_rev table):")
inv_blob = pack_twiddles(PSI_INV_REV)
inv_hex = to_hex_literal(inv_blob)
print(f"  First 64 hex chars: {inv_hex[:64]}")
print(f"  Total length: {len(inv_hex)} chars = {len(inv_blob)} bytes")

# Save
with open('/home/claude/falcon_crosscheck/falcon_twiddles_fwd.hex', 'w') as f:
    f.write(fw_hex)
with open('/home/claude/falcon_crosscheck/falcon_twiddles_inv.hex', 'w') as f:
    f.write(inv_hex)
print("\nSaved to falcon_twiddles_fwd.hex and falcon_twiddles_inv.hex")

# Sanity: verify layer 0 of fwd has [1, 10810, 0, ...]
import struct
layer0 = struct.unpack('>8I', fw_blob[:32])
print(f"\nVerification:")
print(f"  fwd layer 0 source = {list(layer0)}")
print(f"  (expected: [1, 10810, 0, 0, 0, 0, 0, 0])")
assert layer0 == (1, 10810, 0, 0, 0, 0, 0, 0), "layer 0 fwd mismatch"

# Sanity for inverse layer 0
inv_layer0 = struct.unpack('>8I', inv_blob[:32])
print(f"  inv layer 0 source = {list(inv_layer0)}")
print(f"  (expected: [1, 1479, 0, 0, 0, 0, 0, 0])  — 1479 is falcon's psi_inv_rev[1]")
assert inv_layer0 == (1, 1479, 0, 0, 0, 0, 0, 0), "layer 0 inv mismatch"
