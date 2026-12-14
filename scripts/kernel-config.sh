#!/usr/bin/env bash
# Сгенерировать .config: стоковый A41 + целевой фрагмент.
# Запускается на хосте, работу выполняет контейнер a41-builder.
set -euo pipefail
cd "$(dirname "$0")/.."

[ -d kernel-src/.git ] || { echo "ERROR: нет kernel-src (сначала git clone)"; exit 1; }

docker run --rm \
    -v "$PWD":/work \
    -w /work \
    a41-builder bash /work/scripts/_config-inner.sh
