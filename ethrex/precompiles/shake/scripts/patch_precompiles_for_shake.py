#!/usr/bin/env python3
"""
Patch ethrex's LEVM crate to register the SHAKE-256 precompile at 0x21.

Modifies TWO files:

  * `lib.rs`        — adds `pub mod shake_precompile;`
  * `precompiles.rs` — adds:
        - `use crate::shake_precompile::shake;`
        - `pub const SHAKE_PRECOMPILE: Precompile = ...`
        - bumps the explicit length of the PRECOMPILES array
        - pushes SHAKE_PRECOMPILE into PRECOMPILES
        - adds the dispatch entry in execute_precompile()

Designed to layer on top of the VECOP patch (which is expected to already
be applied). All insertions are idempotent.

Run: python3 patch_precompiles_for_shake.py <path/to/precompiles.rs>
The lib.rs path is derived automatically (sibling file).
"""

import re
import sys
from pathlib import Path


def patch_lib_rs(path: Path) -> None:
    text = path.read_text()
    if "pub mod shake_precompile;" in text:
        print(f"[patch_shake] {path.name}: already patched, skipping")
        return

    # Anchor: the `pub mod vecop_gas;` line (added by the VECOP patch).
    # If VECOP isn't applied, fall back to `pub mod tracing;`.
    if "pub mod vecop_gas;" in text:
        anchor = "pub mod vecop_gas;\n"
    elif "pub mod tracing;" in text:
        anchor = "pub mod tracing;\n"
    else:
        raise SystemExit("[patch_shake] no usable anchor in lib.rs")

    payload = anchor + "// SHAKE-256 precompile (added by NVMpy)\npub mod shake_precompile;\n"
    text = text.replace(anchor, payload, 1)
    path.write_text(text)
    print(f"[patch_shake] {path.name}: 1 module declaration added")


def patch_precompiles_rs(path: Path) -> None:
    text = path.read_text()

    if "pub const SHAKE_PRECOMPILE:" in text:
        print(f"[patch_shake] {path.name}: already patched, skipping")
        return

    # ---- 1. `use crate::shake_precompile::shake;` ----
    # Insert right after the `use crate::vecop::vecop;` line (added by VECOP).
    # Fall back to inserting before the first `pub const` if VECOP isn't there.
    if "use crate::vecop::vecop;" in text:
        text = text.replace(
            "use crate::vecop::vecop;\n",
            "use crate::vecop::vecop;\nuse crate::shake_precompile::shake;\n",
            1,
        )
    else:
        # Insert before the first `pub const BLAKE2F_ELEMENT_SIZE` line.
        m = re.search(r"^pub const BLAKE2F_ELEMENT_SIZE", text, re.MULTILINE)
        if not m:
            raise SystemExit("[patch_shake] no usable anchor for `use` statement")
        text = text[:m.start()] + "use crate::shake_precompile::shake;\n\n" + text[m.start():]

    # ---- 2. Const SHAKE_PRECOMPILE — insert after VECOP const if present,
    #         otherwise after P256VERIFY. ----
    shake_const = (
        "\n"
        "/// SHAKE-256 — NVMpy XOF precompile, used by Falcon-NIST hashToPoint (NVMpy / EIP draft).\n"
        "pub const SHAKE_PRECOMPILE: Precompile = Precompile {\n"
        "    address: H160([\n"
        "        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,\n"
        "        0x00, 0x00, 0x00, 0x00, 0x21,\n"
        "    ]),\n"
        "    name: \"SHAKE-256\",\n"
        "    active_since_fork: Osaka,\n"
        "};\n"
    )
    # Find the closing `};` of the VECOP const, or fall back to P256VERIFY.
    vecop_pattern = re.compile(
        r"(pub const VECOP: Precompile = Precompile \{[^}]*\};\s*\n)",
        re.MULTILINE | re.DOTALL,
    )
    p256_pattern = re.compile(
        r"(pub const P256VERIFY: Precompile = Precompile \{[^}]*\};\s*\n)",
        re.MULTILINE | re.DOTALL,
    )
    m = vecop_pattern.search(text) or p256_pattern.search(text)
    if not m:
        raise SystemExit("[patch_shake] could not locate VECOP or P256VERIFY const for anchor")
    text = text[:m.end()] + shake_const + text[m.end():]

    # ---- 3a. Bump the array length ----
    len_pattern = re.compile(r"(pub const PRECOMPILES: \[Precompile; )(\d+)(\] = \[)")
    m = len_pattern.search(text)
    if not m:
        raise SystemExit("[patch_shake] could not locate PRECOMPILES length annotation")
    new_len = str(int(m.group(2)) + 1)
    text = text[:m.start()] + m.group(1) + new_len + m.group(3) + text[m.end():]

    # ---- 3b. Push into the array — insert just before the `];` terminator,
    #         after VECOP if it's there, otherwise after P256VERIFY. ----
    if re.search(r"    VECOP,\n\];", text):
        text = text.replace("    VECOP,\n];", "    VECOP,\n    SHAKE_PRECOMPILE,\n];", 1)
    else:
        text = text.replace("    P256VERIFY,\n];", "    P256VERIFY,\n    SHAKE_PRECOMPILE,\n];", 1)

    # ---- 4. Dispatch table entry — single-byte address, so index by .0[19]. ----
    # Insert after VECOP's dispatch entry if it's there, otherwise after
    # P256VERIFY's. Both inject after a `Some(... as PrecompileFn);` line.
    vecop_dispatch_anchor = (
        "        precompiles[VECOP.address.0[19] as usize] = Some(vecop as PrecompileFn);"
    )
    p256_dispatch_anchor = (
        "        precompiles\n"
        "            [u16::from_be_bytes([P256VERIFY.address.0[18], P256VERIFY.address.0[19]]) as usize] =\n"
        "            Some(p_256_verify as PrecompileFn);"
    )
    shake_dispatch = (
        "        precompiles[SHAKE_PRECOMPILE.address.0[19] as usize] = Some(shake as PrecompileFn);"
    )

    if vecop_dispatch_anchor in text:
        text = text.replace(
            vecop_dispatch_anchor,
            vecop_dispatch_anchor + "\n" + shake_dispatch,
            1,
        )
    elif p256_dispatch_anchor in text:
        text = text.replace(
            p256_dispatch_anchor,
            p256_dispatch_anchor + "\n" + shake_dispatch,
            1,
        )
    else:
        raise SystemExit("[patch_shake] no dispatch anchor found (neither VECOP nor P256VERIFY)")

    path.write_text(text)
    print(f"[patch_shake] {path.name}: 5 insertions applied")


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: patch_precompiles_for_shake.py <path/to/precompiles.rs>")
    precompiles_rs = Path(sys.argv[1])
    if not precompiles_rs.is_file():
        raise SystemExit(f"not a file: {precompiles_rs}")
    lib_rs = precompiles_rs.parent / "lib.rs"
    if not lib_rs.is_file():
        raise SystemExit(f"lib.rs not found: expected {lib_rs}")

    patch_lib_rs(lib_rs)
    patch_precompiles_rs(precompiles_rs)


if __name__ == "__main__":
    main()
