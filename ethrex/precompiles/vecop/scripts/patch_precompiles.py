#!/usr/bin/env python3
"""
Patch ethrex's LEVM crate to register the VECOP precompile at 0x20.

Modifies TWO files:

  * `lib.rs`        — adds `pub mod vecop;` + `pub mod vecop_gas;`
  * `precompiles.rs` — adds:
        - `use crate::vecop::vecop;`
        - `pub const VECOP: Precompile = ...`
        - bumps the explicit length of the PRECOMPILES array
        - pushes VECOP into PRECOMPILES
        - adds the dispatch entry in execute_precompile()

All insertions are idempotent (skip if already applied).

Run: python3 patch_precompiles.py <path/to/precompiles.rs>
The path to lib.rs is derived automatically (sibling file).
"""

import re
import sys
from pathlib import Path


ANCHOR_NOT_FOUND = "anchor not found — ethrex source structure has changed?"


def insert_before(text: str, anchor_pattern: str, payload: str, *, name: str) -> str:
    lines = text.splitlines(keepends=True)
    rx = re.compile(anchor_pattern)
    hits = [i for i, line in enumerate(lines) if rx.search(line)]
    if not hits:
        raise SystemExit(f"[patch_precompiles] {name}: {ANCHOR_NOT_FOUND}\n"
                         f"  pattern: {anchor_pattern}")
    i = hits[0]
    lines.insert(i, payload if payload.endswith("\n") else payload + "\n")
    return "".join(lines)


def patch_lib_rs(path: Path) -> None:
    text = path.read_text()
    if "pub mod vecop;" in text:
        print(f"[patch_precompiles] {path.name}: already patched, skipping")
        return

    # Insert right after `pub mod precompiles;` so VECOP modules sit next to
    # the precompile registration code conceptually.
    payload = (
        "// VECOP precompile modules (added by NVMpy)\n"
        "pub mod vecop;\n"
        "pub mod vecop_gas;\n"
    )
    text = insert_before(
        text,
        r"^pub mod tracing;",   # anchor: the line just after `pub mod precompiles;`
        payload,
        name=f"{path.name} mod declaration",
    )
    path.write_text(text)
    print(f"[patch_precompiles] {path.name}: 2 module declarations added")


def patch_precompiles_rs(path: Path) -> None:
    text = path.read_text()

    if "pub const VECOP:" in text:
        print(f"[patch_precompiles] {path.name}: already patched, skipping")
        return

    # ---- 1. `use crate::vecop::vecop;` ----
    # Insert just before the first `pub const ...` declaration in the file,
    # i.e. after the existing `use ...` block.
    use_payload = "\nuse crate::vecop::vecop;\n"
    text = insert_before(
        text,
        r"^pub const BLAKE2F_ELEMENT_SIZE",
        use_payload,
        name="vecop use",
    )

    # ---- 2. Const VECOP after P256VERIFY ----
    p256_block_pattern = re.compile(
        r"(pub const P256VERIFY: Precompile = Precompile \{[^}]*\};\s*\n)",
        re.MULTILINE | re.DOTALL,
    )
    m = p256_block_pattern.search(text)
    if not m:
        raise SystemExit("[patch_precompiles] could not locate P256VERIFY const")
    vecop_const = (
        "\n"
        "/// VECOP — NVMpy vectorized modular arithmetic precompile (NVMpy / EIP draft).\n"
        "pub const VECOP: Precompile = Precompile {\n"
        "    address: H160([\n"
        "        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,\n"
        "        0x00, 0x00, 0x00, 0x00, 0x20,\n"
        "    ]),\n"
        "    name: \"VECOP\",\n"
        "    active_since_fork: Osaka,\n"
        "};\n"
    )
    text = text[:m.end()] + vecop_const + text[m.end():]

    # ---- 3a. Bump the explicit length of `PRECOMPILES` ----
    len_pattern = re.compile(r"(pub const PRECOMPILES: \[Precompile; )(\d+)(\] = \[)")
    m = len_pattern.search(text)
    if not m:
        raise SystemExit("[patch_precompiles] could not locate PRECOMPILES length annotation")
    new_len = str(int(m.group(2)) + 1)
    text = text[:m.start()] + m.group(1) + new_len + m.group(3) + text[m.end():]

    # ---- 3b. Push VECOP into the list ----
    list_pattern = re.compile(r"(    P256VERIFY,\n)(\];)", re.MULTILINE)
    if not list_pattern.search(text):
        raise SystemExit("[patch_precompiles] could not locate PRECOMPILES list terminator")
    text = list_pattern.sub(r"\1    VECOP,\n\2", text, count=1)

    # ---- 4. Dispatch table entry ----
    # Insert just after the P256VERIFY assignment in `execute_precompile`.
    # VECOP is at 0x20 (single byte), so we index by `.0[19]` like ECRECOVER
    # and unlike P256VERIFY (which uses 2-byte indexing for address 0x100).
    dispatch_anchor = (
        r"        precompiles\s*\n"
        r"            \[u16::from_be_bytes\(\[P256VERIFY\.address\.0\[18\], P256VERIFY\.address\.0\[19\]\]\) as usize\] =\n"
        r"            Some\(p_256_verify as PrecompileFn\);"
    )
    dispatch_payload = (
        "        precompiles[VECOP.address.0[19] as usize] = Some(vecop as PrecompileFn);"
    )
    rx = re.compile(dispatch_anchor, re.MULTILINE)
    m = rx.search(text)
    if not m:
        raise SystemExit("[patch_precompiles] dispatch anchor (P256VERIFY) not found")
    text = text[:m.end()] + "\n" + dispatch_payload + text[m.end():]

    path.write_text(text)
    print(f"[patch_precompiles] {path.name}: 5 insertions applied")


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: patch_precompiles.py <path/to/precompiles.rs>")
    precompiles_rs = Path(sys.argv[1])
    if not precompiles_rs.is_file():
        raise SystemExit(f"not a file: {precompiles_rs}")
    lib_rs = precompiles_rs.parent / "lib.rs"
    if not lib_rs.is_file():
        raise SystemExit(f"lib.rs not found next to precompiles.rs: expected {lib_rs}")

    patch_lib_rs(lib_rs)
    patch_precompiles_rs(precompiles_rs)


if __name__ == "__main__":
    main()
