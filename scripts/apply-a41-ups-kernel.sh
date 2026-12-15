#!/usr/bin/env bash
# Применяет патч A41 UPS к kernel-src (идемпотентно).
# Патч: configs/a41-ups-kernel.patch — sec_battery: окно SOC 50..60 %,
# float без trickle, лимиты тока, температурный стоп, batt_charge_disable.
# Подробности: docs/07-power.md.
set -euo pipefail
cd "$(dirname "$0")/../kernel-src"

PATCH=../configs/a41-ups-kernel.patch
[ -f "$PATCH" ] || { echo "ERROR: нет $PATCH" >&2; exit 1; }

if git apply --reverse --check "$PATCH" 2>/dev/null; then
    echo "[ups] патч A41 UPS уже применён"
    exit 0
fi
if ! git apply --check "$PATCH" 2>/dev/null; then
    echo "ERROR: патч A41 UPS не применяется (kernel-src изменён?)" >&2
    exit 1
fi
git apply "$PATCH"
echo "[ups] патч A41 UPS применён"
