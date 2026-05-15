#!/usr/bin/env python3
"""
Patch crates/vm/levm/Cargo.toml to add:
  - `[build-dependencies] cc = "1.0"` (needed by build.rs to compile C)
  - `vecop_avx2 = []` feature flag

Idempotent.
"""

import sys
from pathlib import Path


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: patch_levm_cargo.py <path/to/levm/Cargo.toml>")
    path = Path(sys.argv[1])
    text = path.read_text()

    changed = False

    # ---- 1. Add [build-dependencies] section if absent ----
    if "[build-dependencies]" not in text:
        # Insert between [dev-dependencies] and [features] sections, which is
        # the conventional spot. Anchor: the `[features]` line.
        if "[features]" not in text:
            raise SystemExit("[patch_levm_cargo] expected [features] section")
        text = text.replace(
            "[features]",
            "[build-dependencies]\ncc = \"1.0\"\n\n[features]",
            1,
        )
        changed = True
        print("[patch_levm_cargo] added [build-dependencies] with cc")
    elif "\ncc " not in text and "\ncc=" not in text:
        # Section exists but cc isn't there yet. Append after the header line.
        text = text.replace(
            "[build-dependencies]\n",
            "[build-dependencies]\ncc = \"1.0\"\n",
            1,
        )
        changed = True
        print("[patch_levm_cargo] added cc to existing [build-dependencies]")

    # ---- 2. Add vecop_avx2 feature ----
    if "vecop_avx2 = []" in text or "vecop_avx2=[]" in text:
        print("[patch_levm_cargo] vecop_avx2 feature already present, skipping")
    else:
        # Insert just after the line with `default = ["secp256k1"]` (the
        # first feature definition). We don't add it to `default` since
        # AVX2 is opt-in.
        anchor = "default = [\"secp256k1\"]\n"
        if anchor not in text:
            raise SystemExit("[patch_levm_cargo] expected `default = [\"secp256k1\"]` line")
        text = text.replace(
            anchor,
            anchor + "vecop_avx2 = []  # NVMpy: AVX2 binding to precompile_fast.c\n",
            1,
        )
        changed = True
        print("[patch_levm_cargo] added vecop_avx2 feature")

    if changed:
        path.write_text(text)
    else:
        print("[patch_levm_cargo] nothing to do")


if __name__ == "__main__":
    main()
