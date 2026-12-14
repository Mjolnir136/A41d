#!/usr/bin/env bash
# Извлечение стоковых firmware-файлов CONSYS (MT6768) из AP-прошивки Samsung.
#
# Что делает:
#   1) tar -xf super.img.lz4 из stock/AP_*.tar.md5;
#   2) lz4 -d -> super.img (Android sparse);
#   3) scripts/sparse-unpack.py -> super.raw;
#   4) scripts/lp-unpack.py dump super.raw vendor vendor.img;
#   5) debugfs вытаскивает /firmware/* из vendor.img в указанный каталог.
#
# Результат (по умолчанию out/stock-firmware/) затем кладётся на телефон в
# /lib/firmware — именно оттуда request_firmware() берёт WIFI_RAM_CODE, ROM-патчи
# и WMT_SOC.cfg.
#
#   ./scripts/extract-stock-firmware.sh [каталог-назначения]
set -euo pipefail
cd "$(dirname "$0")/.."

OUT=${1:-out/stock-firmware}
WORK=${WORK:-out/stock-super}
AP=$(ls stock/AP_*.tar.md5 2>/dev/null | head -1)
[ -n "$AP" ] || { echo "ERROR: нет stock/AP_*.tar.md5"; exit 1; }
mkdir -p "$OUT" "$WORK"

if [ ! -f "$WORK/super.img.lz4" ]; then
    echo "=== tar: super.img.lz4 из $(basename "$AP") ==="
    tar -xf "$AP" -C "$WORK" super.img.lz4
fi
if [ ! -f "$WORK/super.img" ]; then
    echo "=== lz4 -d ==="
    lz4 -d "$WORK/super.img.lz4" "$WORK/super.img"
fi
if [ ! -f "$WORK/super.raw" ]; then
    echo "=== sparse -> raw ==="
    python3 scripts/sparse-unpack.py "$WORK/super.img" "$WORK/super.raw"
fi
if [ ! -f "$WORK/vendor.img" ]; then
    echo "=== LP: выгружаю vendor ==="
    python3 scripts/lp-unpack.py dump "$WORK/super.raw" vendor "$WORK/vendor.img"
fi

echo "=== vendor:/firmware -> $OUT ==="
# rdump выгружает каталог рекурсивно, но создаёт внутри приёмника подкаталог
# firmware/ — разворачиваем его в $OUT. В vendor:/firmware ~2 МБ: патчи CONSYS,
# тач-прошивки, nfc; лишнее не мешает — на телефон кладём только нужное.
TMPD=$(mktemp -d)
debugfs -R "rdump /firmware $TMPD" "$WORK/vendor.img" >/dev/null 2>&1 || true
mv "$TMPD"/firmware/* "$OUT"/ 2>/dev/null || true
rm -rf "$TMPD"
ls -l "$OUT"
echo
echo "Для Wi-Fi достаточно: WIFI_RAM_CODE_soc1_0_1a_1.bin soc1_0_*_hdr.bin"
echo "WMT_SOC.cfg wifi.cfg WIFI BT_FW.cfg fm_cust.cfg"
echo "На телефон: scp $OUT/* root@172.16.42.2:/lib/firmware/"
