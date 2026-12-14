#!/usr/bin/env bash
# Отправить ОДНУ команду в консоль телефона (USB CDC ACM) и снять ответ.
# Нужно, чтобы разбирать зависания без интерактивного picocom: скрипт сам
# открывает порт на чтение-запись, шлёт строку с CR и печатает всё, что
# пришло за N секунд.
#
#   ./scripts/serial-cmd.sh 'dmesg | tail -40'          # 6 с на ответ
#   ./scripts/serial-cmd.sh 'cat /proc/cmdline' 3
#
# Доступ к порту (/dev/ttyACM0 — root:dialout):
#   sudo ./scripts/serial-cmd.sh '...'
# или без sudo, если ты в dialout (проверить: id -nG):
#   sudo usermod -aG dialout "$USER"     # один раз
#   sg dialout -c './scripts/serial-cmd.sh "dmesg | tail -40"'
#
# ВАЖНО: порт занимается монопольно (flock). Если запущен picocom/screen/cat,
# сначала закрой их — picocom: Ctrl-A, затем Ctrl-Q.
set -uo pipefail
cd "$(dirname "$0")/.."

DEV=${DEV:-/dev/ttyACM0}
BAUD=${BAUD:-115200}
OUT=${OUT:-out/logs/serial-cmd.log}
WAIT=${2:-6}

# Диагностика «порт открывается, но в ответ тишина»: cdc_acm выставляет линии
# DCD/DSR по нотификации от телефона, то есть по факту открытия ttyGS0 на его
# стороне. Если они сняты — шелла/getty там нет, и ждать ответа бессмысленно.
if [ "${1:-}" = "--lines" ]; then
    [ -e "$DEV" ] || { echo "ERROR: нет $DEV — телефон не поднял USB-консоль"; exit 1; }
    exec python3 - "$DEV" <<'PY'
import fcntl, os, sys, termios
TIOCMGET = 0x5415
BITS = [('LE', termios.TIOCM_LE), ('DTR', termios.TIOCM_DTR), ('RTS', termios.TIOCM_RTS),
        ('ST', termios.TIOCM_ST), ('SR', termios.TIOCM_SR), ('CTS', termios.TIOCM_CTS),
        ('DCD', termios.TIOCM_CAR), ('RI', termios.TIOCM_RNG), ('DSR', termios.TIOCM_DSR)]
fd = os.open(sys.argv[1], os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
try:
    buf = bytearray(4)
    fcntl.ioctl(fd, TIOCMGET, buf, True)
    m = int.from_bytes(buf, sys.byteorder)
    print('TIOCMGET = 0x%04x' % m)
    print('линии    :', ' '.join(n for n, b in BITS if m & b) or 'все сняты')
    print('телефон  :', 'держит ttyGS0 (DCD/DSR) — шелл есть' if m & (termios.TIOCM_CAR | termios.TIOCM_DSR)
          else 'НЕ держит ttyGS0 — шелла/getty на его стороне нет')
    try:
        fcntl.ioctl(fd, termios.TIOCNXCL)
    except OSError:
        pass
finally:
    os.close(fd)
PY
fi

CMD=${1:?использование: serial-cmd.sh '<команда>' [секунды], либо serial-cmd.sh --lines}

command -v stty >/dev/null || { echo "ERROR: нужен stty"; exit 1; }
[ -e "$DEV" ] || { echo "ERROR: нет $DEV — телефон не поднял USB-консоль"; exit 1; }
[ -r "$DEV" ] && [ -w "$DEV" ] || {
    echo "ERROR: нет доступа к $DEV ($(stat -c '%U:%G %a' "$DEV"))"
    echo "       sudo ./scripts/serial-cmd.sh '$CMD'"
    echo "       либо: sudo usermod -aG dialout \"\$USER\" && sg dialout -c './scripts/serial-cmd.sh ...'"
    exit 1
}

# Монопольная блокировка: иначе будем читать чужой сеанс (picocom держит flock).
exec 8>"$DEV"
if command -v flock >/dev/null; then
    flock -n 8 || { echo "ERROR: $DEV занят (picocom/screen/cat?) — закрой их: Ctrl-A Ctrl-Q"; exit 1; }
fi

mkdir -p "$(dirname "$OUT")"
stty -F "$DEV" "$BAUD" raw -echo -echoe -echok -echoctl -echoke 2>/dev/null \
    || stty -F "$DEV" "$BAUD" raw 2>/dev/null || true

exec 3<>"$DEV"
# сначала выдохнуть всё, что накопилось, чтобы ответ не смешался со старьём
timeout 1 cat <&3 >/dev/null 2>&1 || true

printf '%s\r' "$CMD" >&3
timeout "$WAIT" cat <&3 >"$OUT" 2>/dev/null
exec 3>&-

echo "--- отправлено: $CMD"
echo "--- ответ ($WAIT c, $DEV) -> $OUT:"
sed -e 's/\r$//' "$OUT" | tail -60