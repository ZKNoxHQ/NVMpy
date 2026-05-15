#!/usr/bin/env bash
set -euo pipefail

# ======================================================================
# create_vecop_fork_ethrex_avx2.sh
#
# Step 2 of the NVMpy → ethrex port: enable the AVX2 C kernel.
# Prerequisite: step 1 must already be applied (run create_vecop_fork_ethrex.sh first).
#
# This script:
#   1. Copies precompile_fast.c/h from work_NVMpy/precompile/ into ethrex's
#      crates/vm/levm/c/  (single source of truth: same C file, no fork)
#   2. Adds build.rs + vecop_ffi.rs to crates/vm/levm/
#   3. Patches Cargo.toml: adds `cc` build-dep + `vecop_avx2` feature
#   4. Patches vecop.rs: inserts AVX2 dispatch with runtime CPU detection
#   5. Builds and tests with the feature enabled
#
# Usage:
#   ./create_vecop_fork_ethrex_avx2.sh
#   ./create_vecop_fork_ethrex_avx2.sh /custom/ethrex
#   ./create_vecop_fork_ethrex_avx2.sh /custom/ethrex --check
#   ./create_vecop_fork_ethrex_avx2.sh /custom/ethrex --undo
# ======================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
NVMPY_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"   # parent of ethrex_precompile_avx2

# Parse args: a leading `--flag` is interpreted as MODE, anything else as
# ETHREX_DIR. Order-independent: `./script /path --check` and `./script --check`
# (with default path) both work.
ETHREX_DIR="${ETHREX_DIR:-$HOME/Desktop/github/ethrex}"
MODE=""
for arg in "$@"; do
    case "$arg" in
        --check|--undo) MODE="$arg" ;;
        --*)            echo "Unknown flag: $arg" >&2; exit 2 ;;
        *)              ETHREX_DIR="$arg" ;;
    esac
done

# Path to the C source — from the geth fork's precompile/ directory.
# Default: sibling `precompile/` of ethrex_precompile_avx2/ inside the NVMpy repo.
GETH_PRECOMPILE_DIR="${GETH_PRECOMPILE_DIR:-$NVMPY_ROOT/precompile}"

LEVM_DIR="$ETHREX_DIR/crates/vm/levm"
LEVM_SRC="$LEVM_DIR/src"
LEVM_C="$LEVM_DIR/c"
PRECOMPILES_RS="$LEVM_SRC/precompiles.rs"
VECOP_RS="$LEVM_SRC/vecop.rs"

CYAN='\033[0;36m'; GREEN='\033[0;32m'; RED='\033[0;31m'
YELLOW='\033[0;33m'; BOLD='\033[1m'; NC='\033[0m'
info()  { echo -e "${CYAN}[INFO]${NC}  $*"; }
ok()    { echo -e "${GREEN}[ OK ]${NC}  $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
fail()  { echo -e "${RED}[FAIL]${NC}  $*"; exit 1; }

echo ""
echo -e "${BOLD}======================================================${NC}"
echo -e "${BOLD}  VECOP Precompile -- Ethrex AVX2 Binding (Step 2)${NC}"
echo -e "${BOLD}======================================================${NC}"
echo "  ethrex dir:      $ETHREX_DIR"
echo "  geth precompile: $GETH_PRECOMPILE_DIR"
echo "  mode:            ${MODE:-(apply)}"
echo ""

# ----- Prerequisites -----
[ -f "$VECOP_RS" ] || fail "vecop.rs not found — apply step 1 first (create_vecop_fork_ethrex.sh)"
[ -f "$PRECOMPILES_RS" ] || fail "precompiles.rs not found in ethrex"
[ -d "$GETH_PRECOMPILE_DIR" ] || fail "geth precompile dir not found at $GETH_PRECOMPILE_DIR \
(set GETH_PRECOMPILE_DIR=/path/to/work_NVMpy/precompile)"
[ -f "$GETH_PRECOMPILE_DIR/precompile_fast.c" ] || fail "precompile_fast.c not found in $GETH_PRECOMPILE_DIR"

# ======================================================================
# --undo
# ======================================================================
if [ "$MODE" = "--undo" ]; then
    info "Reverting AVX2 changes..."
    rm -f "$LEVM_DIR/build.rs"
    rm -f "$LEVM_SRC/vecop_ffi.rs"
    rm -rf "$LEVM_C"

    # Restore Cargo.toml and vecop.rs via git
    (cd "$ETHREX_DIR" && git checkout -- \
        crates/vm/levm/Cargo.toml \
        crates/vm/levm/src/vecop.rs 2>/dev/null) \
        && ok "Cargo.toml and vecop.rs restored from git" \
        || warn "Could not restore via git — revert manually if needed"

    ok "AVX2 step undone (step 1 still in place)."
    exit 0
fi

# ======================================================================
# --check
# ======================================================================
if [ "$MODE" = "--check" ]; then
    info "Dry run — would do the following:"
    echo ""
    echo "  Copy C source:"
    echo "    $GETH_PRECOMPILE_DIR/precompile_fast.c → $LEVM_C/precompile_fast.c"
    echo "    $GETH_PRECOMPILE_DIR/precompile_fast.h → $LEVM_C/precompile_fast.h"
    echo ""
    echo "  Install Rust files:"
    echo "    $SCRIPT_DIR/build.rs                   → $LEVM_DIR/build.rs"
    echo "    $SCRIPT_DIR/src/vecop_ffi.rs           → $LEVM_SRC/vecop_ffi.rs"
    echo ""
    echo "  Patch (via Python):"
    echo "    $LEVM_DIR/Cargo.toml   (add [build-dependencies] cc, feature vecop_avx2)"
    echo "    $LEVM_SRC/vecop.rs     (add mod vecop_ffi + run_general dispatcher)"
    echo ""
    ok "Dry run complete. Remove --check to apply."
    exit 0
fi

# ======================================================================
# Step 1: Copy C source
# ======================================================================
info "Step 1/4: Copying C source (single source of truth with geth fork)"
mkdir -p "$LEVM_C"
cp "$GETH_PRECOMPILE_DIR/precompile_fast.c" "$LEVM_C/precompile_fast.c"
cp "$GETH_PRECOMPILE_DIR/precompile_fast.h" "$LEVM_C/precompile_fast.h"
ok "  precompile_fast.c + .h ($(wc -l <"$LEVM_C/precompile_fast.c") lines of C)"

# Add a README so it's clear where this comes from
cat > "$LEVM_C/README.md" <<EOF
# VECOP AVX2 Kernel

This directory contains the C source for the VECOP precompile's AVX2 fast path.

**Source of truth**: \`$GETH_PRECOMPILE_DIR/precompile_fast.c\`

These files are **copies** placed here by NVMpy's
\`create_vecop_fork_ethrex_avx2.sh\` script. Don't edit them in place —
edit the geth-fork master copy, then re-run the script.

Compiled by \`build.rs\` when the \`vecop_avx2\` Cargo feature is on:

\`\`\`
cargo build --release --features vecop_avx2
\`\`\`

See ethrex_precompile_avx2/README.md in the NVMpy repo for details.
EOF

# ======================================================================
# Step 2: Install Rust files
# ======================================================================
info "Step 2/4: Installing Rust files"

cp "$SCRIPT_DIR/build.rs"           "$LEVM_DIR/build.rs"
ok "  build.rs"

cp "$SCRIPT_DIR/src/vecop_ffi.rs"   "$LEVM_SRC/vecop_ffi.rs"
ok "  vecop_ffi.rs (extern \"C\" bindings)"

# ======================================================================
# Step 3: Patch Cargo.toml and vecop.rs
# ======================================================================
info "Step 3/4: Patching Cargo.toml and vecop.rs"

python3 "$SCRIPT_DIR/scripts/patch_levm_cargo.py" "$LEVM_DIR/Cargo.toml"
python3 "$SCRIPT_DIR/scripts/patch_vecop_rs.py"   "$VECOP_RS"

# ======================================================================
# Step 4: Build & test
# ======================================================================
if [ "${NO_BUILD:-0}" = "1" ]; then
    warn "Step 4/4 skipped (NO_BUILD=1)"
else
    info "Step 4/4: Building with --features vecop_avx2 and running tests"
    cd "$ETHREX_DIR"
    if ! command -v cargo >/dev/null; then
        warn "cargo not in PATH — skipping build"
    else
        cargo build -p ethrex-levm --features vecop_avx2 2>&1 | tail -5
        ok "  build succeeded with vecop_avx2 feature"

        info "Running tests with the feature on..."
        cargo test -p ethrex-levm vecop --features vecop_avx2 2>&1 | tail -20
        ok "  all vecop tests pass with AVX2 feature on"
    fi
fi

echo ""
echo -e "${BOLD}======================================================${NC}"
echo -e "${BOLD}  VECOP AVX2 binding installed${NC}"
echo -e "${BOLD}======================================================${NC}"
echo ""
echo "Default build (pure Rust):"
echo "    cargo build --release"
echo ""
echo "AVX2 build (production):"
echo "    cargo build --release --features vecop_avx2"
echo ""
echo "Dev node with AVX2:"
echo "    cargo run --release --features vecop_avx2 -- --dev --datadir memory"
echo ""
echo "Cross-check test (Rust vs AVX2 bit-exact):"
echo "    cargo test -p ethrex-levm avx2_matches_rust --features vecop_avx2"
echo ""
echo "Re-run the smoke test against the AVX2 node:"
echo "    Edit test_ethrex.sh to add --features vecop_avx2 to the cargo run line"
echo ""
