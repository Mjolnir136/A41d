#!/usr/bin/env bash
# Сборка ядра: Image.gz + модули (внутри контейнера a41-builder).
set -euo pipefail
cd "$(dirname "$0")/.."

[ -f kernel-src/.config ] || { echo "ERROR: нет kernel-src/.config (сначала ./scripts/kernel-config.sh)"; exit 1; }

docker run --rm \
    -v "$PWD":/work \
    -w /work/kernel-src \
    a41-builder bash -lc '
        set -euo pipefail
        export ARCH=arm64
        export CROSS_COMPILE=aarch64-linux-gnu-
        export CC="ccache aarch64-linux-gnu-gcc"
        export CCACHE_DIR=/work/out/.ccache
        NPROC=$(nproc)

        EXTRA=""
        if [ -f /work/configs/extra-includes.txt ]; then
            EXTRA=$(tr "\n" " " < /work/configs/extra-includes.txt)
        fi
        KCFLAGS="-fgnu89-inline $EXTRA"
        echo "KCFLAGS=$KCFLAGS"

        echo "=== make Image.gz (-j$NPROC) ==="
        make -j"$NPROC" KCFLAGS="$KCFLAGS" Image.gz

        echo "=== make modules (-j$NPROC) ==="
        make -j"$NPROC" KCFLAGS="$KCFLAGS" modules

        mkdir -p /work/out/modules
        cp -v arch/arm64/boot/Image.gz /work/out/Image.gz
        make -j"$NPROC" INSTALL_MOD_PATH=/work/out/modules modules_install

        echo
        echo "=== результат ==="
        ls -lh /work/out/Image.gz
        du -sh /work/out/modules
    '
