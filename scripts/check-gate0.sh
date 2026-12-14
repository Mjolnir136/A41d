#!/usr/bin/env bash
# Проверка готовности к Гейту 0: инструменты хоста, стоковая прошивка,
# заголовок стокового boot.img против configs/bootimg-a41.env, наличие дампов.
#
# Использование:
#   ./scripts/check-gate0.sh                  # автопоиск прошивки в stock/
#   ./scripts/check-gate0.sh path/AP_*.tar.md5
set -uo pipefail
cd "$(dirname "$0")/.."

BACKUP=out/backup
PARSER=toolchain/mkbootimg/parse_bootimg.py
mkdir -p "$BACKUP"

ok()   { printf '  \033[32m[OK]\033[0m   %s\n' "$*"; }
no()   { printf '  \033[31m[НЕТ]\033[0m  %s\n' "$*"; }
warn() { printf '  \033[33m[!]\033[0m    %s\n' "$*"; }
head_() { printf '\n=== %s ===\n' "$*"; }

MISSING=0
HAVE_STOCK=0

# ---------------------------------------------------------------------------
head_ "1. Инструменты хоста"
if command -v lz4 >/dev/null; then
    ok "lz4 ($(lz4 --version 2>&1 | head -1))"
else
    warn "lz4 не найден — распаковка пойдёт через контейнер a41-builder"
fi
if command -v heimdall >/dev/null; then
    ok "heimdall ($(heimdall version 2>/dev/null | tail -1 || echo '?'))"
else
    no "heimdall не установлен: sudo apt install heimdall-flash"
    MISSING=1
fi
if [ -f /etc/udev/rules.d/99-a41-usb.rules ]; then
    ok "udev-правило 99-a41-usb.rules установлено"
else
    warn "нет /etc/udev/rules.d/99-a41-usb.rules (heimdall будет требовать sudo):"
    warn "  sudo cp configs/99-a41-usb.rules /etc/udev/rules.d/ && sudo udevadm control --reload-rules"
    warn "  sudo udevadm trigger --subsystem-match=usb --action=change"
fi
if python3 -c 'import mtkclient' >/dev/null 2>&1 || command -v mtk >/dev/null; then
    ok "mtkclient (дампы/восстановление)"
else
    warn "mtkclient нет — не нужен, если стоковая прошивка совпала по сборке"
fi

# ---------------------------------------------------------------------------
head_ "2. Стоковая прошивка"
AP="${1:-}"
if [ -z "$AP" ]; then
    AP=$(find stock -maxdepth 3 \( -name 'AP_*.tar.md5' -o -name 'AP_*.tar' \) 2>/dev/null | head -1)
fi
if [ -n "$AP" ] && [ -f "$AP" ]; then
    ok "прошивка: $AP ($(du -h "$AP" | cut -f1))"
else
    no "AP_*.tar.md5 не найден (положить в stock/ или передать путём)"
    AP=""
    MISSING=1
fi

# ---------------------------------------------------------------------------
head_ "3. Заголовок стокового boot.img"
STOCK="$BACKUP/stock-boot.img"
if [ -n "$AP" ] && [ ! -f "$STOCK" ]; then
    tar -tf "$AP" 2>/dev/null | grep -q 'boot\.img\.lz4' \
        || warn "в архиве нет boot.img.lz4 — проверить вручную"
    echo "  извлекаю boot.img.lz4 ..."
    tar -xf "$AP" --wildcards 'boot.img.lz4' 2>/dev/null || tar -xf "$AP" boot.img.lz4 2>/dev/null
    if [ -f boot.img.lz4 ]; then
        if command -v lz4 >/dev/null; then
            lz4 -d -f boot.img.lz4 "$STOCK" >/dev/null 2>&1
        else
            docker run --rm -v "$PWD":/work -w /work a41-builder \
                lz4 -d -f boot.img.lz4 out/backup/stock-boot.img >/dev/null 2>&1
        fi
        rm -f boot.img.lz4
    fi
fi

if [ -f "$STOCK" ]; then
    ok "распакован: $STOCK ($(stat -c %s "$STOCK") байт)"
    python3 "$PARSER" "$STOCK" > "$BACKUP/stock-boot.header.txt" 2>&1 \
        && ok "заголовок разобран: $BACKUP/stock-boot.header.txt"

    # DTB из стокового boot.img — он нужен нашему boot.img (ядро без appended DTB).
    if [ ! -f "$BACKUP/stock-boot.dtb" ]; then
        rm -rf "$BACKUP/.unpack" && mkdir -p "$BACKUP/.unpack"
        python3 toolchain/mkbootimg/unpack_bootimg.py \
            --boot_img "$STOCK" --out "$BACKUP/.unpack" >/dev/null 2>&1 || true
        [ -f "$BACKUP/.unpack/dtb" ] && mv -f "$BACKUP/.unpack/dtb" "$BACKUP/stock-boot.dtb"
        rm -rf "$BACKUP/.unpack"
    fi
    if [ -f "$BACKUP/stock-boot.dtb" ]; then
        ok "DTB извлечён: $BACKUP/stock-boot.dtb ($(stat -c %s "$BACKUP/stock-boot.dtb") байт)"
    else
        no "DTB из стокового boot.img не извлечён — pack-bootimg.sh откажется собирать"
        MISSING=1
    fi

    hdr() { sed -n "s/^$1[[:space:]]*=[[:space:]]*//p" "$BACKUP/stock-boot.header.txt" | head -1; }
    S_BASE=$(hdr deviceinfo_flash_offset_base)
    S_KOFF=$(hdr deviceinfo_flash_offset_kernel)
    S_ROFF=$(hdr deviceinfo_flash_offset_ramdisk)
    S_TOFF=$(hdr deviceinfo_flash_offset_tags)
    S_PAGE=$(hdr deviceinfo_flash_pagesize)
    S_HVER=$(hdr deviceinfo_header_version)
    S_CMDL=$(hdr deviceinfo_kernel_cmdline)

    # shellcheck disable=SC1091
    ( source configs/bootimg-a41.env
      printf '%s\n' "$BOOT_BASE" "$BOOT_KERNEL_OFFSET" "$BOOT_RAMDISK_OFFSET" \
                    "$BOOT_TAGS_OFFSET" "$BOOT_PAGESIZE" "$BOOT_HEADER_VERSION" ) > /tmp/.a41env
    mapfile -t E < /tmp/.a41env
    rm -f /tmp/.a41env

    MISMATCH=()
    cmp_field() { # cmp_field <имя> <сток> <профиль> <ключ env>
        local n=$1 s=$2 p=$3 k=$4
        if [ -n "$s" ] && [ "$(printf '%d' "$s" 2>/dev/null)" = "$(printf '%d' "$p" 2>/dev/null)" ]; then
            ok "$n: $s (совпадает)"
        else
            warn "$n: сток $s ≠ профиль $p"
            MISMATCH+=("$k=$s")
        fi
    }
    echo
    cmp_field "base"           "$S_BASE" "${E[0]:-}" BOOT_BASE
    cmp_field "kernel_offset"  "$S_KOFF" "${E[1]:-}" BOOT_KERNEL_OFFSET
    cmp_field "ramdisk_offset" "$S_ROFF" "${E[2]:-}" BOOT_RAMDISK_OFFSET
    cmp_field "tags_offset"    "$S_TOFF" "${E[3]:-}" BOOT_TAGS_OFFSET
    cmp_field "pagesize"       "$S_PAGE" "${E[4]:-}" BOOT_PAGESIZE
    cmp_field "header_version" "$S_HVER" "${E[5]:-}" BOOT_HEADER_VERSION
    echo
    echo "  cmdline стока: $S_CMDL"

    if [ ${#MISMATCH[@]} -gt 0 ]; then
        echo
        warn "профиль не совпал со стоком. Вписать в configs/bootimg-a41.env:"
        for m in "${MISMATCH[@]}"; do echo "    $m"; done
        MISSING=1
    else
        ok "профиль configs/bootimg-a41.env совпадает со стоковым boot.img"
        HAVE_STOCK=1
    fi
else
    no "заголовок проверить нечем — нет $STOCK"
    MISSING=1
fi

# ---------------------------------------------------------------------------
head_ "4. Наш out/boot.img"
if [ ! -f out/boot.img ]; then
    warn "out/boot.img нет — собрать: ./scripts/pack-bootimg.sh"
else
    python3 "$PARSER" out/boot.img > "$BACKUP/our-boot.header.txt" 2>&1
    ohdr() { sed -n "s/^$1[[:space:]]*:[[:space:]]*//p" "$BACKUP/our-boot.header.txt" | head -1; }
    O_DTB=$(ohdr dtb_size)
    S_DTB=$(sed -n "s/^dtb_size[[:space:]]*:[[:space:]]*//p" "$BACKUP/stock-boot.header.txt" | head -1)
    B_SZ=$(stat -c %s out/boot.img)
    ok "out/boot.img: $((B_SZ/1024/1024)) МБ (раздел BOOT — 32 МБ)"
    if [ "${O_DTB:-0}" -eq 0 ] 2>/dev/null; then
        no "в boot.img нет DTB (dtb_size=0) — ядро без appended DTB не загрузится"
        no "пересобрать: ./scripts/pack-bootimg.sh"
        MISSING=1
    else
        ok "DTB в boot.img: $O_DTB байт (в стоке ${S_DTB:-?})"
        if [ -n "${S_DTB:-}" ] && [ "$O_DTB" != "$S_DTB" ]; then
            warn "размер DTB отличается от стокового — убедиться, что взят $BACKUP/stock-boot.dtb"
        fi
    fi
fi

# ---------------------------------------------------------------------------
head_ "5. Дампы разделов (mtkclient, BROM)"
for p in boot dtbo vbmeta seccfg; do
    f="$BACKUP/${p}-stock.img"
    if [ -f "$f" ]; then
        ok "$p: $f ($(stat -c %s "$f") байт)"
    elif [ "$HAVE_STOCK" -eq 1 ]; then
        warn "$p: дампа нет — не критично, $p берём из прошивки"
    else
        no "$p: нет ни дампа, ни стоковой прошивки ($f)"
        MISSING=1
    fi
done

# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
head_ "6. Целостность стоковой прошивки"
if [ -n "$AP" ] && [ -f "$AP" ]; then
    if [ -f "$BACKUP/ap-md5.ok" ]; then
        ok "md5 уже проверялся: $(cat "$BACKUP/ap-md5.ok")"
    else
        echo "  считаю md5 ($(du -h "$AP" | cut -f1)) ..."
        if python3 scripts/verify-tarmd5.py "$AP" > "$BACKUP/ap-md5.log" 2>&1; then
            sed -n 's/^md5:[[:space:]]*/  md5: /p' "$BACKUP/ap-md5.log" | head -1
            sed -n 's/^md5:[[:space:]]*//p' "$BACKUP/ap-md5.log" | head -1 > "$BACKUP/ap-md5.ok"
            ok "md5 сошёлся — прошивка целая"
        else
            no "md5 НЕ сошёлся — файл битый/недокачан: $BACKUP/ap-md5.log"
            MISSING=1
        fi
    fi
fi

# ---------------------------------------------------------------------------
head_ "7. Итог"
if [ "$MISSING" -eq 0 ]; then
    echo "  Гейт 0 пройден: можно шить (docs/05-flash.md)."
else
    cat <<'EOF'
  Гейт 0 не пройден. Осталось (по порядку):

  1) Поставить инструменты хоста и разрешить USB без sudo:
       sudo apt install heimdall-flash lz4
       sudo cp configs/99-a41-usb.rules /etc/udev/rules.d/
       sudo udevadm control --reload-rules
       sudo udevadm trigger --subsystem-match=usb --action=change

  2) Скачать прошивку A415FXXS8DXE2 (Frija/Samloader/зеркала) в stock/
     и запустить: ./scripts/check-gate0.sh

  3) Разблокировать загрузчик (сотрёт данные!): docs/01-gate0.md §0.4
  4) Проверить связь: heimdall print-pit --no-reboot
  5) Повторить: ./scripts/check-gate0.sh

  Дампы (mtkclient) не обязательны: если сборка совпала, boot/dtbo/vbmeta
  берутся из стоковой прошивки байт-в-байт. Нужны — docs/01-gate0.md §0.3.
EOF
    exit 1
fi
