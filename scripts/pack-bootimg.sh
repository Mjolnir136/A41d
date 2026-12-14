#!/usr/bin/env bash
# Упаковка boot.img: Image.gz + initramfs -> out/boot.img (AOSP boot image v2).
set -euo pipefail
cd "$(dirname "$0")/.."

# shellcheck disable=SC1091
source configs/bootimg-a41.env

# Дополнительный профиль поверх основного (например, диагностический cmdline):
#   BOOT_ENV=configs/bootimg-a41-diag.env BOOT_OUT=out/boot-diag.img ./scripts/pack-bootimg.sh
#
# Защита от «прошил не тот образ»: если BOOT_OUT называется *diag*, профиль
# подхватывается сам. Иначе легко получить out/boot-diag.img со стоковым
# cmdline — без a41.debug и a41screenlog=text: initramfs уходит в switch_root,
# отладочный шелл и usb_doctor не запускаются, а на экране нет ни одной строки
# [a41-init] (так выглядели архивные фото v11; локальные фото в репозиторий не входят).
if [ -z "${BOOT_ENV:-}" ] && [[ "${BOOT_OUT:-}" == *diag* ]]; then
    BOOT_ENV=configs/bootimg-a41-diag.env
    echo "BOOT_OUT=${BOOT_OUT} -> подключаю профиль ${BOOT_ENV}"
fi

if [ -n "${BOOT_ENV:-}" ]; then
    [ -f "$BOOT_ENV" ] || { echo "ERROR: нет $BOOT_ENV"; exit 1; }
    # shellcheck disable=SC1090
    source "$BOOT_ENV"
fi

# Диагностический образ обязан нести a41.debug: без него initramfs монтирует
# rootfs и уходит в switch_root — ни шелла, ни usb_doctor, ни отчёта на экране.
if [[ "${BOOT_OUT:-}" == *diag* ]] && [[ "$BOOT_CMDLINE" != *a41.debug* ]]; then
    echo "ERROR: в BOOT_CMDLINE нет a41.debug, а образ диагностический:"
    echo "       BOOT_CMDLINE=$BOOT_CMDLINE"
    exit 1
fi

: "${BOOT_BASE:?}" "${BOOT_KERNEL_OFFSET:?}" "${BOOT_RAMDISK_OFFSET:?}" "${BOOT_TAGS_OFFSET:?}"

[ -f out/Image.gz ]          || { echo "ERROR: нет out/Image.gz"; exit 1; }
[ -f out/initramfs.cpio.gz ] || { echo "ERROR: нет out/initramfs.cpio.gz"; exit 1; }

DTB="${BOOT_DTB:-out/backup/stock-boot.dtb}"
if [ ! -f "$DTB" ]; then
    cat <<EOF
ERROR: нет DTB: $DTB

Ядро собрано без CONFIG_BUILD_ARM64_APPENDED_DTB_IMAGE, поэтому дерево устройств
должно лежать в самом boot.img (в стоке dtb_size = 99303 байта). Взять его из
стоковой прошивки:

    ./scripts/check-gate0.sh          # сам извлечёт stock-boot.dtb и stock-boot.img
EOF
    exit 1
fi

MKBOOTIMG=toolchain/mkbootimg/mkbootimg.py
[ -f "$MKBOOTIMG" ] || { echo "ERROR: нет $MKBOOTIMG"; exit 1; }

python3 "$MKBOOTIMG" \
    --header_version "$BOOT_HEADER_VERSION" \
    --kernel   out/Image.gz \
    --ramdisk out/initramfs.cpio.gz \
    --dtb        "$DTB" \
    --dtb_offset "$BOOT_DTB_OFFSET" \
    --board      "${BOOT_BOARD:-}" \
    --base            "$BOOT_BASE" \
    --kernel_offset   "$BOOT_KERNEL_OFFSET" \
    --ramdisk_offset  "$BOOT_RAMDISK_OFFSET" \
    --tags_offset     "$BOOT_TAGS_OFFSET" \
    --pagesize        "$BOOT_PAGESIZE" \
    --cmdline         "$BOOT_CMDLINE" \
    --os_version      "$BOOT_OS_VERSION" \
    --os_patch_level  "$BOOT_OS_PATCH_LEVEL" \
    --output          "${BOOT_OUT:-out/boot.img}"

echo
echo "=== ${BOOT_OUT:-out/boot.img} ==="
ls -lh "${BOOT_OUT:-out/boot.img}"
python3 toolchain/mkbootimg/parse_bootimg.py "${BOOT_OUT:-out/boot.img}" || true

SIZE=$(stat -c %s "${BOOT_OUT:-out/boot.img}")
LIMIT=$((32*1024*1024))
if [ "$SIZE" -gt "$LIMIT" ]; then
    echo "ВНИМАНИЕ: boot.img больше 32 МБ ($((SIZE/1024/1024)) МБ) — раздел BOOT не вместит!"
    exit 2
fi
echo "OK: $(du -h "${BOOT_OUT:-out/boot.img}" | cut -f1) (лимит 32 МБ соблюдён)"
