#!/usr/bin/env bash
# Обёртка: выполнить команду внутри контейнера сборщика с примонтированным проектом.
# Использование: ./scripts/kernel-in-docker.sh "make help"
set -euo pipefail
cd "$(dirname "$0")/.."
exec docker run --rm -it \
    -v "$PWD":/work \
    -w /work \
    -e ARCH=arm64 \
    -e CROSS_COMPILE=aarch64-linux-gnu- \
    a41-builder bash -lc "$*"
