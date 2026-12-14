#!/usr/bin/env bash
# Пакетный опрос USB-консоли телефона (CDC ACM): весь набор команд за один
# захват порта. serial-cmd.sh шлёт одну строку и ждёт 6 с, поэтому десяток
# вопросов превращается в минуту ожиданий; здесь один сеанс, один лог.
#
#   ./scripts/acm-probe.sh                     # стандартный набор (USB, rootfs)
#   ./scripts/acm-probe.sh --raw 'ls /sys' 'cat /proc/uptime'
#   WAIT=20 OUT=out/logs/x.log ./scripts/acm-probe.sh
#
# Доступ: /dev/ttyACM0 — root:dialout. Ставим правило из репозитория (в нём есть
# строка про ttyACM, которой нет в старых копиях в /etc):
#   sudo cp configs/99-a41-usb.rules /etc/udev/rules.d/
#   sudo udevadm control --reload-rules && sudo udevadm trigger --subsystem-match=tty
# после этого порт 0666 и sudo не нужен. Иначе: sudo ./scripts/acm-probe.sh
#
# Команды уходят в шелл initramfs (busybox sh), поэтому только applet'ы:
# cat/ls/grep/tail/head/sleep/dmesg/mount. crutch-файлы (/proc, /sys) должны быть
# смонтированы — в v17 init монтирует их до USB.
set -uo pipefail
cd "$(dirname "$0")/.."

DEV=${DEV:-/dev/ttyACM0}
BAUD=${BAUD:-115200}
WAIT=${WAIT:-10}
OUT=${OUT:-out/logs/acm-probe.log}

RAW=0
[ "${1:-}" = "--raw" ] && { RAW=1; shift; }

# Маркеры печатает сам телефон (echo ___N), чтобы в логе было видно, чей это
# вывод, даже если шелл не успел ответить на часть команд.
if [ "$RAW" = 1 ]; then
    CMDS=("$@")
    [ "${#CMDS[@]}" -gt 0 ] || { echo "ERROR: --raw требует хотя бы одну команду"; exit 1; }
else
    CMDS=(
        'cat /proc/cmdline'
        'cat /proc/uptime'
        'cat /proc/partitions'
        'cat /proc/net/dev'
        'ls /sys/class/net'
        'ls -l /sys/class/udc'
        'cat /sys/kernel/config/usb_gadget/a41/UDC'
        'cat /a41-stage'
        'ls -l /dev | head -30'
        'dmesg | grep -i -e rndis -e gether -e usb0 -e udc -e gadget | tail -25'
    )
fi

[ -e "$DEV" ] || { echo "ERROR: нет $DEV — телефон не поднял USB-консоль"; exit 1; }
[ -r "$DEV" ] && [ -w "$DEV" ] || {
    echo "ERROR: нет доступа к $DEV ($(stat -c '%U:%G %a' "$DEV"))"
    echo "       sudo cp configs/99-a41-usb.rules /etc/udev/rules.d/ && \\"
    echo "       sudo udevadm control --reload-rules && sudo udevadm trigger --subsystem-match=tty"
    echo "       либо: sudo $0 $*"
    exit 1
}

command -v stty >/dev/null || { echo "ERROR: нужен stty"; exit 1; }

# Монопольный захват: picocom/screen держат flock, и мы бы читали чужой сеанс.
exec 8>"$DEV"
if command -v flock >/dev/null; then
    flock -n 8 || { echo "ERROR: $DEV занят (picocom/screen?) — закрой: Ctrl-A Ctrl-Q"; exit 1; }
fi

mkdir -p "$(dirname "$OUT")"
stty -F "$DEV" "$BAUD" raw -echo -echoe -echok -echoctl -echoke 2>/dev/null \
    || stty -F "$DEV" "$BAUD" raw 2>/dev/null || true

exec 3<>"$DEV"
# выдохнуть накопленное, чтобы ответ не смешался с прошлым выводом
timeout 1 cat <&3 >/dev/null 2>&1 || true

n=0
for c in "${CMDS[@]}"; do
    n=$((n + 1))
    printf 'echo ___%d\r' "$n" >&3
    printf '%s\r' "$c" >&3
    sleep 0.2
done
printf 'echo ___end\r' >&3

timeout "$WAIT" cat <&3 >"$OUT" 2>/dev/null
exec 3>&-
exec 8>&-

echo "--- отправлено команд: ${#CMDS[@]} (ждал $WAIT c, $DEV)"
echo "--- лог: $OUT"
sed -e 's/\r$//' "$OUT" | grep -v '^$' | tail -80
