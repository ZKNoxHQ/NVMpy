"""Paths of the pqverifiers benches (NVMpy/pqverifiers/bench), all relative to the repository.

build/ethfalcon and build/ethdilithium are the upstream clones at the pinned commits with the
overlay copied in (setup.sh); PQV_BUILD moves them. The VECOP mirror and its gas table come
from tools/gasbench (nvmevm.py reads precompile/vecop_gas_table.go).
"""
import os, shutil, sys
from pathlib import Path

BENCH = Path(__file__).resolve().parent
PQ = BENCH.parent
REPO = PQ.parent
GASBENCH = REPO / "tools" / "gasbench"
BUILD = Path(os.environ.get("PQV_BUILD", PQ / "build"))
EF = BUILD / "ethfalcon"
ED = BUILD / "ethdilithium"
EF_OUT = EF / "out"
ED_OUT = ED / "out"
sys.path.insert(0, str(GASBENCH))
sys.path.insert(0, str(BENCH))


def solc():
    """solc 0.8.30 for the Yul objects: $SOLC, forge's copy, then the PATH"""
    for c in (os.environ.get("SOLC"), str(Path.home() / ".svm" / "0.8.30" / "solc-0.8.30"), shutil.which("solc")):
        if c and Path(c).exists():
            return c
    raise SystemExit("solc 0.8.30 not found: set SOLC")
