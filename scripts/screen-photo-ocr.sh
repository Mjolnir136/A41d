#!/usr/bin/env bash
# Распознать текст с фотографий экрана телефона (локальный каталог screen/…;
# сами фото в репозиторий не входят) и напечатать его.
#
# Зачем: экранный лог a41_screenlog снимают фотоаппаратом, и глазами в 10 кадрах
# по ~70 строк искать нужную строку (например, [a41-init] usb:) — долго. Этот
# скрипт поворачивает кадр (телефон обычно снят боком), обрезает область экрана,
# увеличивает её и прогоняет tesseract в контейнере, печатая текст, из которого
# grep'ом сразу видно, что в кадр попало, а что нет.
#
# Примеры:
#   ./scripts/screen-photo-ocr.sh                        # все screen/log2/*.jpg
#   ./scripts/screen-photo-ocr.sh screen/log2/photo_1*.jpg
#   ./scripts/screen-photo-ocr.sh -g 'a41-init|muic|carrier' screen/log2
#   ./scripts/screen-photo-ocr.sh -c 175,280,1080,695 -r 90 screen/log2   # против часовой
#
# Требуется docker и python3 с Pillow на хосте; образ a41-ocr (ubuntu + tesseract)
# собирается автоматически при первом запуске.
set -euo pipefail
cd "$(dirname "$0")/.."

GREP=
CROP=170,275,1090,700
ROT=270            # поворот по часовой стрелке (Pillow: rotate(270) == CW 90°)
ARGS=()

while [ $# -gt 0 ]; do
    case "$1" in
        -g|--grep) GREP="${2:?нужен шаблон}"; shift 2 ;;
        -c|--crop) CROP="${2:?нужен x0,y0,x1,y1}"; shift 2 ;;
        -r|--rot)  ROT="${2:?нужен угол}"; shift 2 ;;
        -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
        *) ARGS+=("$1"); shift ;;
    esac
done

# по умолчанию — все кадры из screen/log2
if [ ${#ARGS[@]} -eq 0 ]; then
    ARGS=(screen/log2)
fi

FILES=()
for a in "${ARGS[@]}"; do
    if [ -d "$a" ]; then
        while IFS= read -r f; do FILES+=("$f"); done < <(find "$a" -maxdepth 1 \( -iname '*.jpg' -o -iname '*.png' \) | sort)
    else
        FILES+=("$a")
    fi
done

[ ${#FILES[@]} -gt 0 ] || { echo "нет изображений"; exit 1; }

echo "=== кадров: ${#FILES[@]}, crop=$CROP, rot=$ROT ==="

# 1. подготовка: обрезать экран, повернуть, инвертировать (чёрное на белом)
WORK=$(mktemp -d /tmp/a41-ocr.XXXXXX)
trap 'rm -rf "$WORK"' EXIT

python3 - "$WORK" "$CROP" "$ROT" "${FILES[@]}" <<'PY'
import os, sys
from PIL import Image, ImageOps

work, crop, rot = sys.argv[1], sys.argv[2], int(sys.argv[3])
x0, y0, x1, y1 = (int(v) for v in crop.split(','))

for i, path in enumerate(sys.argv[4:], 1):
    im = Image.open(path).convert('L').crop((x0, y0, x1, y1)).rotate(rot, expand=True)
    im = ImageOps.autocontrast(im, cutoff=1)
    im = ImageOps.invert(im)
    w, h = im.size
    im = im.resize((w * 3, h * 3), Image.LANCZOS)
    name = '%02d_%s.png' % (i, os.path.basename(path).rsplit('.', 1)[0])
    im.save(os.path.join(work, name))
    print('  %s' % path)
PY

# 2. распознавание в контейнере
if ! docker image inspect a41-ocr:latest >/dev/null 2>&1; then
    echo "=== собираю образ a41-ocr (ubuntu 22.04 + tesseract) ==="
    docker rm -f a41-ocr-build >/dev/null 2>&1 || true
    docker run --name a41-ocr-build ubuntu:22.04 bash -c \
        'apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq tesseract-ocr' >/dev/null
    docker commit a41-ocr-build a41-ocr:latest >/dev/null
    docker rm -f a41-ocr-build >/dev/null
fi

docker run --rm -v "$WORK":/w a41-ocr:latest bash -c \
    'cd /w && for f in *.png; do tesseract "$f" "${f%.png}" --psm 6 -l eng >/dev/null 2>&1; done'

# 3. вывод (при -g — только совпавшие строки, с именем файла)
for f in "$WORK"/*.txt; do
    name=$(basename "$f" .txt)
    if [ -n "$GREP" ]; then
        grep -Ein -- "$GREP" "$f" | sed "s|^|${name}:|" || true
    else
        echo "--- $name"
        cat "$f"
    fi
done
