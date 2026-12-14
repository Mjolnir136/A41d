#!/usr/bin/env bash
# Пересоздать /dev/ttyACM* на хосте, если порт отдаёт "Device or resource busy"
# (EBUSY) после убитого picocom/screen/minicom: перепривязывает cdc_acm к
# интерфейсам телефона и возвращает узлу группу users, чтобы дальше работать
# без sudo. Запускать через sudo — единственное, что скрипту нужно от root.
#
#   sudo ./scripts/usb-console-reset.sh           # перепривязка cdc_acm
#   sudo ./scripts/usb-console-reset.sh --reset   # если не помогло: USBDEVFS_RESET
#
# Телефонный шелл при перепривязке не страдает: она делается на стороне хоста,
# g_serial на телефоне продолжает жить. USBDEVFS_RESET (--reset) перечисляет
# устройство заново — после него консоль на телефоне может перезапуститься.
set -uo pipefail
cd "$(dirname "$0")/.."

GROUP_ACCESS=${GROUP_ACCESS:-users}
RESET=0
[ "${1:-}" = "--reset" ] && RESET=1

[ "$(id -u)" = 0 ] || { echo "ERROR: нужен root: sudo $0 $*"; exit 1; }

DEV=$(ls /dev/ttyACM* 2>/dev/null | head -1 || true)
[ -n "$DEV" ] || { echo "ERROR: нет /dev/ttyACM* — подключи кабель и включи телефон"; exit 1; }

SYS=$(readlink -f "/sys/class/tty/$(basename "$DEV")/device")   # .../1-7:2.0
USBDEV=$(dirname "$SYS")                                        # .../1-7
BUSID=$(basename "$USBDEV")                                     # 1-7
INTF=$(basename "$SYS")                                         # 1-7:2.0
echo "узел: $DEV   интерфейс: $INTF   usb: $BUSID ($(stat -c '%U:%G %a' "$DEV"))"

# все интерфейсы этого устройства, занятые cdc_acm
mapfile -t ACM_INTF < <(
    for d in "$USBDEV/$BUSID":*; do
        [ -e "$d" ] || continue
        [ "$(basename "$(readlink -f "$d/driver" 2>/dev/null)")" = cdc_acm ] && basename "$d"
    done
)
[ "${#ACM_INTF[@]}" -gt 0 ] || { echo "cdc_acm не привязан к $BUSID — сообщи это, нужен другой путь"; exit 1; }
echo "интерфейсы cdc_acm: ${ACM_INTF[*]}"

unbind_bind() {
    local reverse=() i
    for ((i = ${#ACM_INTF[@]} - 1; i >= 0; i--)); do reverse+=("${ACM_INTF[i]}"); done
    for i in "${reverse[@]}"; do
        echo "$i" > /sys/bus/usb/drivers/cdc_acm/unbind 2>/dev/null && echo "  unbind $i"
    done
    sleep 1
    for i in "${ACM_INTF[@]}"; do
        echo "$i" > /sys/bus/usb/drivers/cdc_acm/bind 2>/dev/null && echo "  bind   $i"
    done
}

try_open() {
    # open(2) до конца: EBUSY виден только на реальном открытии
    python3 - "$1" <<'PY'
import errno, os, sys, fcntl, termios
try:
    fd = os.open(sys.argv[1], os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
except OSError as e:
    print(f"  open: {errno.errorcode.get(e.errno, e.errno)} ({e.strerror})")
    sys.exit(1)
try:                      # снять возможный TIOCEXCL от прерванного picocom
    fcntl.ioctl(fd, termios.TIOCNXCL)
except OSError:
    pass
print("  open: OK")
os.close(fd)
PY
}

echo "-> перепривязка cdc_acm"
unbind_bind
for _ in $(seq 1 50); do [ -e "$DEV" ] && break; sleep 0.1; done
[ -e "$DEV" ] || { echo "ERROR: $DEV не появился после перепривязки"; exit 1; }

chgrp "$GROUP_ACCESS" "$DEV" && chmod 660 "$DEV"
echo "права: $(stat -c '%U:%G %a' "$DEV")"
if try_open "$DEV"; then
    echo "ГОТОВО: $DEV открывается"
    exit 0
fi

if [ "$RESET" = 0 ]; then
    echo "EBUSY остался. Попробуй: sudo $0 --reset"
    exit 1
fi

BUSNUM=$(cat "$USBDEV/busnum"); DEVNUM=$(cat "$USBDEV/devnum")
NODE=$(printf '/dev/bus/usb/%03d/%03d' "$BUSNUM" "$DEVNUM")
echo "-> USBDEVFS_RESET $NODE"
python3 - "$NODE" <<'PY'
import ctypes, fcntl, os, sys
USBDEVFS_RESET = 0x5514          # _IO('U', 20)
fd = os.open(sys.argv[1], os.O_RDWR)
try:
    fcntl.ioctl(fd, USBDEVFS_RESET, 0)
    print("  reset: OK")
except OSError as e:
    print(f"  reset: {e}"); sys.exit(1)
finally:
    os.close(fd)
PY
for _ in $(seq 1 100); do [ -e "$DEV" ] && break; sleep 0.1; done
sleep 1
[ -e "$DEV" ] && { chgrp "$GROUP_ACCESS" "$DEV"; chmod 660 "$DEV"; }
try_open "$DEV" || { echo "ERROR: порт всё ещё не открывается — телефон, вероятно, уже не отвечает, нужен re-plug"; exit 1; }
echo "ГОТОВО: $DEV открывается"