#!/usr/bin/env bash
# Собрать Docker-образ сборщика (Ubuntu 22.04 + aarch64 GCC + dtc).
set -euo pipefail
cd "$(dirname "$0")/.."
docker build -t a41-builder -f Dockerfile.builder .
echo "OK: image a41-builder ready"
