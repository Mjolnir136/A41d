#!/usr/bin/env bash
# Запись консоли телефона (USB CDC ACM) в файл — без picocom, чтобы работало
# неинтерактивно и ловило загрузку целиком.
#
# Скрипт сам ждёт устройство и ПЕРЕоткрывает порт: при перезагрузке телефона
# гаджет отключается и перечисляется заново (меняются номер USB-устройства и
# узел /dev/ttyACM*), поэтому `cat`/picocom на уже открытом узле просто
# замолкают, хотя телефон жив и пишет.
#
#   sudo ./scripts/serial-log.sh                       # /dev/ttyACM0 -> out/logs/serial.log
#   sudo ./scripts/serial-log.sh /dev/ttyACM0 out/logs/boot-v9.log
#
# Права: /dev/ttyACM0 — root:dialout. Либо sudo, либо
#   sudo usermod -aG dialout "$USER"   (нужен перелогин)
set -uo pipefail
cd "$(dirname "$0")/.."

DEV=${1:-/dev/ttyACM0}
LOG=${2:-${LOG:-out/logs/serial.log}}
BAUD=${BAUD:-115200}

command -v stty >/dev/null || { echo "ERROR: нужен stty"; exit 1; }
mkdir -p "$(dirname "$LOG")"

if [ ! -e "$DEV" ]; then
    echo "нет $DEV — жду (телефон поднимет USB-консоль после загрузки ядра)"
fi
if [ -e "$DEV" ] && [ ! -r "$DEV" ]; then
    echo "ERROR: $DEV не читается ($(stat -c '%U:%G' "$DEV")). Запусти через sudo"
    echo "       или добавь себя в dialout: sudo usermod -aG dialout \"\$USER\" + перелогин"
    exit 1
fi

echo "консоль: $DEV @ $BAUD -> $LOG (Ctrl-C для выхода)"
waited=0
while :; do
    if [ ! -e "$DEV" ]; then
        if [ "$waited" -eq 0 ]; then
            echo "[$(date +%H:%M:%S)] жду $DEV ..."
            waited=1
        fi
        sleep 0.5
        continue
    fi
    waited=0
    printf '%s\n' "--- $(date '+%F %T') консоль $DEV подключена ---" | tee -a "$LOG"
    # raw + без эха: телефон может прислать или принять служебные символы
    stty -F "$DEV" "$BAUD" raw -echo -echoe -echok -echoctl -echoke 2>/dev/null \
        || stty -F "$DEV" "$BAUD" raw 2>/dev/null \
        || true
    cat "$DEV" 2>/dev/null | tee -a "$LOG"
    printf '%s\n' "--- $(date '+%F %T') $DEV пропал, жду переподключения ---" | tee -a "$LOG"
    sleep 0.5
done
