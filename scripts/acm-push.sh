#!/usr/bin/env bash
# Отправить команду (или файл) в консоль телефона через FIFO агента acm-console.py.
#
#   ./scripts/acm-push.sh 'uname -r'
#   ./scripts/acm-push.sh --file scripts/fb-stat.pl /tmp/fbstat.pl
#
# Файл передаётся в base64 кусками (CHUNK символов), чтобы строка команды
# не превышала буфер tty; после сборки на телефоне печатается OK_<имя>.
set -euo pipefail

FIFO=${A41_ACM_FIFO:-/tmp/a41-acm-in}
CHUNK=${A41_ACM_CHUNK:-900}

push() { printf '%s\r' "$1" > "$FIFO"; }

if [ "${1:-}" = "--file" ]; then
    src=${2:?нужен локальный файл}
    dst=${3:?нужен путь на телефоне}
    tag=$(basename "$dst" | tr -c 'a-zA-Z0-9' '_')
    b64=$(base64 -w0 "$src")
    push "rm -f /tmp/$tag.b64"
    sleep 1
    off=0
    while [ "$off" -lt "${#b64}" ]; do
        push "printf '%s' '${b64:$off:$CHUNK}' >> /tmp/$tag.b64"
        off=$((off + CHUNK))
        sleep 1
    done
    push "base64 -d /tmp/$tag.b64 > $dst && chmod +x $dst && echo OK_$tag"
    exit 0
fi

[ $# -ge 1 ] || { echo "использование: $0 'команда' | --file <локальный> <удалённый>" >&2; exit 2; }
push "$*"
