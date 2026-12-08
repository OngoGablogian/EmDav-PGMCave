#!/usr/bin/env bash
# Linux build of the Pocket bitstream, run inside an ubuntu:22.04 container by
# .github/workflows/build.yml. Mirrors Build.ps1: map -> fit -> asm, a fresh
# quartus_sta per timing corner (Check-Corner.tcl), then the final checks and
# bit-reversal in tools/finish_build.py.
#
# Local use (Docker, from the repository root):
#   docker run --rm -v "$PWD":/work -v /path/to/intelFPGA_lite:/opt/intelFPGA_lite \
#       -w /work ubuntu:22.04 bash tools/ci-build.sh
set -euo pipefail

QUARTUS_ROOT="${QUARTUS_ROOT:-/opt/intelFPGA_lite/23.1std/quartus}"
export PATH="$QUARTUS_ROOT/bin:$PATH"
export LANG=C.UTF-8 LC_ALL=C.UTF-8

if ! command -v python3 >/dev/null || [ ! -e /usr/lib/x86_64-linux-gnu/libtinfo.so.5 ]; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends python3 locales libtinfo5 libncurses5 \
        libglib2.0-0 libfontconfig1 libfreetype6 libx11-6 libxext6 libxrender1 libxtst6 \
        libxi6 libsm6 libice6 libxft2 libpng16-16 zlib1g libstdc++6 >/dev/null
fi

command -v quartus_map >/dev/null || { echo "Quartus not found in $QUARTUS_ROOT/bin" >&2; exit 1; }
quartus_sh --version | head -n 3

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/src/fpga"
for stage in quartus_map quartus_fit quartus_asm; do
    echo "::group::$stage"
    "$stage" ap_core
    echo "::endgroup::"
done
# A fresh STA process per corner avoids a Quartus 23.1 internal error when it
# changes delay models on this design (same as Build.ps1).
for model in fast slow; do
    for temperature in 0 85; do
        echo "::group::timing $model ${temperature}C"
        quartus_sta -t ../../tools/Check-Corner.tcl "$model" "$temperature"
        echo "::endgroup::"
    done
done
cd "$ROOT"
python3 tools/finish_build.py
