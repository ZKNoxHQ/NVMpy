#!/usr/bin/env bash
# nvmpy_env.sh — Source this from any NVMpy script.
# Detects AVX2 and sets VECOP_GO_TAGS for go build/test.

if [ -z "${VECOP_GO_TAGS:-}" ]; then
    if grep -qm1 ' avx2 ' /proc/cpuinfo 2>/dev/null; then
        export VECOP_GO_TAGS="urfave_cli_no_docs,ckzg,vecop_avx2"
        echo "  [NVMpy] AVX2 detected → C/AVX2 kernel"
    else
        export VECOP_GO_TAGS="urfave_cli_no_docs,ckzg"
        echo "  [NVMpy] No AVX2 → pure Go kernel"
    fi
fi
