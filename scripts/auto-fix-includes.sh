#!/usr/bin/env bash
# Авто-поиск include-путей: собираем ядро, парсим "fatal error: X.h",
# находим заголовок (сначала рядом с включающим файлом, потом по дереву,
# приоритет — пути с mt6768) и дописываем -I в configs/extra-includes.txt.
#
# Запуск: ./scripts/auto-fix-includes.sh [макс. итераций]
set -uo pipefail
cd "$(dirname "$0")/.."
K=kernel-src
INC=configs/extra-includes.txt
MAX=${1:-15}
touch "$INC"

resolve() { # $1 = включающий файл, $2 = заголовок -> печатает каталог для -I
    local file="${1#./}" hdr="$2" d i found

    d=$(dirname "$file")
    for i in 1 2 3 4 5; do
        if [ -f "$K/$d/$hdr" ]; then echo "$d"; return 0; fi
        [ "$d" = "." ] && break
        d=$(dirname "$d")
    done

    found=$(find "$K" -path "$K/.git" -prune -o -path "*/$hdr" -print 2>/dev/null)
    [ -z "$found" ] && return 1

    local pick=""
    pick=$(echo "$found" | grep 'mt6768' | head -1)
    [ -z "$pick" ] && pick=$(echo "$found" | head -1)

    pick="${pick#$K/}"
    echo "${pick%/$hdr}"
}

for iter in $(seq 1 "$MAX"); do
    echo "=============== итерация $iter ==============="
    ./scripts/kernel-build.sh > out/build.log 2>&1
    rc=$?

    if [ $rc -eq 0 ]; then
        echo "СБОРКА УСПЕШНА (итерация $iter)"
        exit 0
    fi

    mapfile -t ERRORS < <(grep -oE '^[^ ]+:[0-9]+:[0-9]+: fatal error: [^:]+: No such file or directory' out/build.log \
        | sed -E 's/^([^:]+):[0-9]+:[0-9]+: fatal error: (.*): No such file or directory/\1|\2/')

    if [ ${#ERRORS[@]} -eq 0 ]; then
        echo "Не удалось найти include-ошибки. Смотри out/build.log:"
        grep -E 'error:|Error [0-9]' out/build.log | head -20
        exit 1
    fi

    added=0
    for e in "${ERRORS[@]}"; do
        file="${e%%|*}"; hdr="${e##*|}"
        # define_trace.h собирает путь как "<TRACE_INCLUDE_PATH>/<file>",
        # у MTK это даёт ".//foo_trace.h" — срезаем все ведущие "./" и "/"
        while [ "${hdr#./}" != "$hdr" ] || [ "${hdr#/}" != "$hdr" ]; do
            hdr="${hdr#./}"; hdr="${hdr#/}"
        done
        dir=$(resolve "$file" "$hdr") || { echo "  ?? не найден: $hdr (в $file)"; continue; }
        if ! grep -qx -- "-I/work/$K/$dir" "$INC" 2>/dev/null; then
            echo "-I/work/$K/$dir" >> "$INC"
            echo "  + -I$K/$dir   (для $hdr)"
            added=$((added+1))
        fi
    done

    if [ $added -eq 0 ]; then
        echo "Новых путей не добавлено — нужен ручной разбор."
        grep -E 'error:' out/build.log | head -20
        exit 1
    fi
done

echo "Достигнут лимит итераций ($MAX)"
exit 1
