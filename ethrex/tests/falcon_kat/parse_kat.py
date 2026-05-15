#!/usr/bin/env python3
"""
Parse a NIST Falcon-512 KAT (.rsp) file and emit one line per vector:

    <count> <mlen> <pk_hex> <sm_hex>

Usage:
    parse_kat.py <KAT_FILE> [N_MAX]

If N_MAX is given, only the first N_MAX vectors are emitted.
"""

import re
import sys


def main() -> int:
    if len(sys.argv) < 2:
        print("usage: parse_kat.py <KAT_FILE> [N_MAX]", file=sys.stderr)
        return 2
    path = sys.argv[1]
    n_max = int(sys.argv[2]) if len(sys.argv) > 2 else 100

    text = open(path).read()
    blocks = re.split(r"(?m)^count = ", text)
    emitted = 0
    for b in blocks[1:]:  # skip the header before the first count
        try:
            count = int(re.match(r"(\d+)", b).group(1))
            mlen  = int(re.search(r"mlen = (\d+)",         b).group(1))
            pk    =     re.search(r"pk = ([0-9A-Fa-f]+)",  b).group(1)
            sm    =     re.search(r"sm = ([0-9A-Fa-f]+)",  b).group(1)
        except (AttributeError, ValueError):
            continue
        if emitted >= n_max:
            break
        print(f"{count} {mlen} 0x{pk} 0x{sm}")
        emitted += 1

    return 0


if __name__ == "__main__":
    sys.exit(main())
