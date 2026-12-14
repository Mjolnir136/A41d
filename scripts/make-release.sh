#!/usr/bin/env bash
# Собрать готовые релизные файлы A41 в dist/:
#   AP_A41_Debian12_<VERSION>.tar.md5      — Odin AP (boot + userdata, lz4)
#   A41-Debian12-<VERSION>-linux.tar.gz    — Heimdall bundle (raw images + scripts)
#   SHA256SUMS-<VERSION>.txt
#
# Требует готовые out/boot.img, out/rootfs.img, out/logs/pit.txt, lz4, debugfs.
# По умолчанию отказывается упаковывать rootfs с SSH host-ключами, machine-id,
# Wi-Fi-профилем или проприетарными firmware CONSYS (для публичного релиза).
# Для личной сборки с firmware: ./scripts/make-release.sh --allow-firmware
#
# Переменные: VERSION (по умолчанию YYYYMMDD), DIST (dist).
set -euo pipefail
cd "$(dirname "$0")/.."

ALLOW_FIRMWARE=0
for a in "$@"; do
    case "$a" in
        --allow-firmware) ALLOW_FIRMWARE=1 ;;
        -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
        *) echo "ERROR: неизвестный аргумент: $a (есть --allow-firmware, --help)" >&2; exit 2 ;;
    esac
done

for c in lz4 debugfs tar gzip md5sum sha256sum python3; do
    command -v "$c" >/dev/null 2>&1 || { echo "ERROR: не найдена команда $c" >&2; exit 1; }
done
for f in out/boot.img out/rootfs.img out/logs/pit.txt; do
    [ -f "$f" ] || { echo "ERROR: нет $f (собрать: ./rootfs/build.sh, ./scripts/pack-bootimg.sh)" >&2; exit 1; }
done

VERSION=${VERSION:-$(date +%Y%m%d)}
DIST=${DIST:-dist}
BASE="A41-Debian12-${VERSION}"
TAR="AP_A41_Debian12_${VERSION}.tar"
mkdir -p "$DIST"

echo "=== проверка артефактов ==="
python3 scripts/inspect-bootimg.py out/boot.img | sed -n '1,12p'
e2fsck -fn out/rootfs.img >/dev/null || { echo "ERROR: e2fsck нашёл ошибки в out/rootfs.img" >&2; exit 1; }
echo "  e2fsck: OK"

if debugfs -R 'ls /etc/ssh' out/rootfs.img 2>/dev/null | grep -q 'ssh_host_'; then
    echo "ERROR: в rootfs.img есть SSH host-ключи — пересобрать ./rootfs/build.sh" >&2
    exit 1
fi
if debugfs -R 'ls /etc/wpa_supplicant' out/rootfs.img 2>/dev/null \
    | awk '{print $NF}' | grep -qx 'wpa_supplicant-wlan0\.conf'; then
    echo "ERROR: в rootfs.img есть Wi-Fi профиль wpa_supplicant-wlan0.conf" >&2
    exit 1
fi
MID=$(debugfs -R 'cat /etc/machine-id' out/rootfs.img 2>/dev/null | tr -d '\r\n')
if [ -n "$MID" ]; then
    echo "ERROR: в rootfs.img не пуст /etc/machine-id ($MID) — пересобрать ./rootfs/build.sh" >&2
    exit 1
fi
FW=$(debugfs -R 'ls /lib/firmware' out/rootfs.img 2>/dev/null \
    | awk '$NF != "." && $NF != ".." && NF >= 9 {n++} END {print n+0}')
if [ "$FW" -gt 0 ]; then
    if [ "$ALLOW_FIRMWARE" -eq 1 ]; then
        echo "ВНИМАНИЕ: в rootfs.img $FW файлов firmware (проприетарные Samsung/MTK) — НЕ распространять публично."
    else
        echo "ERROR: в rootfs.img есть проприетарные firmware ($FW файлов)." >&2
        echo "       Публичная сборка: WITH_FIRMWARE=0 ./rootfs/build.sh" >&2
        echo "       Личная сборка с firmware: ./scripts/make-release.sh --allow-firmware" >&2
        exit 1
    fi
else
    echo "  firmware CONSYS: нет (публичная сборка)"
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

echo "=== lz4 ==="
lz4 -f -9 --content-size -B6 out/boot.img "$TMP/boot.img.lz4"
lz4 -f -9 --content-size -B6 out/rootfs.img "$TMP/userdata.img.lz4"

echo "=== Odin AP: $TAR.md5 ==="
tar -C "$TMP" --format=gnu --owner=0 --group=0 --numeric-owner \
    -cf "$TMP/$TAR" boot.img.lz4 userdata.img.lz4
MD5=$(md5sum "$TMP/$TAR" | awk '{print $1}')
printf '%s  %s\n' "$MD5" "$TAR" >> "$TMP/$TAR"
mv "$TMP/$TAR" "$DIST/$TAR.md5"
python3 scripts/verify-tarmd5.py "$DIST/$TAR.md5" >/dev/null
echo "  md5: $MD5"

echo "=== Linux/Heimdall bundle: $BASE-linux.tar.gz ==="
B="$TMP/bundle/$BASE"
mkdir -p "$B"/{out/logs,scripts,configs,docs}
install -m 0644 out/boot.img "$B/out/boot.img"
install -m 0644 out/rootfs.img "$B/out/rootfs.img"
install -m 0644 out/logs/pit.txt "$B/out/logs/pit.txt"
install -m 0755 scripts/flash-a41.sh scripts/usb-net.sh scripts/acm-console.py \
    scripts/serial-log.sh scripts/extract-stock-firmware.sh \
    scripts/sparse-unpack.py scripts/lp-unpack.py scripts/verify-tarmd5.py "$B/scripts/"
install -m 0644 configs/99-a41-usb.rules configs/99-a41-serial.rules "$B/configs/"
install -m 0644 docs/*.md "$B/docs/"
install -m 0644 README.md LICENSE "$B/"
( cd "$B" && sha256sum out/boot.img out/rootfs.img > SHA256SUMS )

cat > "$B/INSTALL.md" <<EOF
# A41 Debian 12 server — установка ($BASE)

Образы: \`out/boot.img\` (BOOT), \`out/rootfs.img\` (USERDATA, Debian 12 ext4 2 ГБ).
Устройство: Samsung Galaxy A41 SM-A415F (MT6768), загрузчик разблокирован
(Knox сгорает навсегда). Не трогать EFS/sec_efs (\`mmcblk0p3/p4\`).

## Установка с Linux (Heimdall)

1. Установить пакеты: \`sudo apt install heimdall-flash python3\`.
2. Выключить телефон, зажать Vol Up + Vol Down, подключить кабель,
   на синем экране коротко нажать Vol Up — Download Mode (USB \`04e8:685d\`).
3. Прошить: \`sudo ./scripts/flash-a41.sh --wait\`
   (PIT для SM-A415F уже в \`out/logs/pit.txt\`; пишутся \`boot\` и \`userdata\`).
4. Отключить кабель, Power ~10 с, затем включить. Первый старт долгий:
   \`resize2fs\` растягивает 2 ГБ на весь раздел (~50 ГБ), это минуты.
5. Вход: \`root\` / \`a41\` (сразу \`passwd\`). Консоль USB:
   \`sudo ./scripts/serial-log.sh\` или \`sudo screen /dev/ttyACM0 115200\`.
   Сеть USB: \`sudo ./scripts/usb-net.sh\`, затем \`ssh root@172.16.42.2\`.

## Wi-Fi

Проприетарные firmware CONSYS из стоковой прошивки Samsung в публичный образ
не входят. Если у вас есть своя \`AP_*.tar.md5\` и Linux-хост:

\`\`\`sh
mkdir -p stock && cp /path/to/AP_*.tar.md5 stock/
./scripts/extract-stock-firmware.sh        # нужны lz4, debugfs, python3
scp out/stock-firmware/* root@172.16.42.2:/lib/firmware/
ssh root@172.16.42.2 'systemctl restart a41-wifi'
ssh root@172.16.42.2 'a41-wifi-setup.sh "<SSID>" "<пароль>"'
\`\`\`

Без firmware система работает, Wi-Fi просто пропускается при загрузке.

## Odin (Windows)

Альтернатива одним файлом: \`AP_A41_Debian12_${VERSION}.tar.md5\` (лежит в \`dist/\`).
Odin3 → AP → выбрать файл → Start (загрузчик разблокирован). Те же оговорки:
только SM-A415F, не трогать EFS, первый старт долгий, вход \`root\`/\`a41\`.

## Откат

Download Mode + стоковая прошивка Samsung через Odin (AP + CSC) либо
\`heimdall flash --boot <stock-boot.img> --userdata <stock-userdata.img>\`.
Подробности — \`docs/05-flash.md\` и \`docs/06-wifi.md\`.
EOF
chmod 0644 "$B/INSTALL.md"

tar -C "$TMP/bundle" -czf "$DIST/$BASE-linux.tar.gz" "$BASE"

echo "=== проверка упаковки ==="
mkdir -p "$TMP/check"
if ! tar -C "$TMP/check" -xf "$DIST/$TAR.md5" 2>/dev/null; then
    # GNU tar может ругаться на md5-хвост после end-of-archive; файлы уже извлечены
    [ -f "$TMP/check/boot.img.lz4" ] && [ -f "$TMP/check/userdata.img.lz4" ] || {
        echo "ERROR: не удалось извлечь tar из $TAR.md5" >&2; exit 1;
    }
fi
lz4 -dc "$TMP/check/boot.img.lz4" > "$TMP/check/boot.img"
lz4 -dc "$TMP/check/userdata.img.lz4" > "$TMP/check/userdata.img"
cmp "$TMP/check/boot.img" out/boot.img
cmp "$TMP/check/userdata.img" out/rootfs.img
echo "  Odin tar: boot.img + userdata.img совпадают с исходными"
tar -tzf "$DIST/$BASE-linux.tar.gz" > "$TMP/bundle.list"
grep -q "$BASE/out/rootfs.img" "$TMP/bundle.list"
echo "  Linux bundle: архив читается"

( cd "$DIST" && sha256sum "$TAR.md5" "$BASE-linux.tar.gz" > "SHA256SUMS-${VERSION}.txt" )
echo
echo "=== готово: $DIST ==="
ls -lh "$DIST/$TAR.md5" "$DIST/$BASE-linux.tar.gz" "$DIST/SHA256SUMS-${VERSION}.txt"
cat "$DIST/SHA256SUMS-${VERSION}.txt"
