#!/usr/bin/env bash
# Прошивка a41 ОДНОЙ сессией Heimdall: boot.img + rootfs.img.
#
# Зачем скрипт: Heimdall сверяет имя раздела с PIT строго по регистру. На
# Samsung A41 (MT6768) имена в PIT в нижнем регистре (`boot`, `userdata`),
# поэтому привычное `--BOOT` падает с
#   ERROR: Partition "BOOT" does not exist in the specified PIT.
# Скрипт берёт настоящие имена из out/logs/pit.txt.
#
# Использование:
#   ./scripts/flash-a41.sh            # boot + userdata
#   ./scripts/flash-a41.sh --only-boot
#   BOOT_IMG=out/boot-diag.img ./scripts/flash-a41.sh --only-boot   # другой образ
set -euo pipefail
cd "$(dirname "$0")/.."

PIT=out/logs/pit.txt
BOOT_IMG=${BOOT_IMG:-out/boot.img}
ROOT_IMG=${ROOT_IMG:-out/rootfs.img}
LOG=out/logs/flash.log

ONLY_BOOT=0
DRY_RUN=0
WAIT=0
for a in "$@"; do
    case "$a" in
        --only-boot) ONLY_BOOT=1 ;;
        --dry-run)   DRY_RUN=1 ;;
        --wait)      WAIT=1 ;;
        *) echo "ERROR: неизвестный аргумент: $a (есть --only-boot, --dry-run, --wait)"; exit 2 ;;
    esac
done

[ -f "$PIT" ] || { echo "ERROR: нет $PIT — снять: heimdall print-pit --no-reboot > $PIT"; exit 1; }
[ -f "$BOOT_IMG" ] || { echo "ERROR: нет $BOOT_IMG — собрать: ./scripts/pack-bootimg.sh"; exit 1; }
if [ "$ONLY_BOOT" -eq 0 ]; then
    [ -f "$ROOT_IMG" ] || { echo "ERROR: нет $ROOT_IMG — собрать: ./rootfs/build.sh"; exit 1; }
fi

# Имя раздела из PIT без учёта регистра, но в том виде, как оно записано.
name_of() {
    sed -n 's/^Partition Name:[[:space:]]*//p' "$PIT" \
        | awk -v w="$1" 'tolower($0) == w { print; exit }'
}

P_BOOT=$(name_of boot)
P_USER=$(name_of userdata)
[ -n "$P_BOOT" ] || { echo "ERROR: в PIT не найден раздел boot"; exit 1; }

if [ "$ONLY_BOOT" -eq 1 ]; then
    ARGS=("--$P_BOOT" "$BOOT_IMG")
else
    [ -n "$P_USER" ] || { echo "ERROR: в PIT не найден раздел userdata"; exit 1; }
    ARGS=("--$P_BOOT" "$BOOT_IMG" "--$P_USER" "$ROOT_IMG")
fi

if [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY-RUN: heimdall flash ${ARGS[*]} --no-reboot"
    exit 0
fi

# Подсказка «как войти в Download Mode» — общая для --wait и обычного запуска.
dm_hint() {
    cat <<'EOF'
  Как войти в Download Mode:
   1. ОТКЛЮЧИТЬ кабель (с подключённым телефон уходит в зарядку, а не в сброс).
   2. Power + Vol Down держать 7-10 с — принудительный сброс.
   3. Как только экран погас: зажать Vol Up + Vol Down, ВСТАВИТЬ кабель,
      на синем экране — короткое нажатие Vol Up.

  Если телефон вместо сброса снова грузит наше ядро (логи бегут по экрану):
   - держать только Power 20-30 с, до полного гашения (жёсткое отключение
     питания на PMIC), выждать 10 с — и повторить шаг 3;
   - если 10 с мало, то же самое с Power + Vol Down 20 с;
   - крайний случай — дать батарее сесть (на экране лог, значит телефон
     греется и разряжается сам, это часы, а не сутки).

  В Download Mode USB определяется как 04e8:685d, экран синий/бирюзовый
  с надписью «Downloading...».
EOF
}

if ! lsusb -d 04e8:685d >/dev/null 2>&1; then
    if [ "$WAIT" -eq 1 ]; then
        echo "Ждём Download Mode (USB 04e8:685d): опрос раз в секунду, до 15 минут."
        dm_hint
        echo "Ctrl-C — отмена."
        for _ in $(seq 1 900); do
            lsusb -d 04e8:685d >/dev/null 2>&1 && break
            sleep 1
        done
        lsusb -d 04e8:685d >/dev/null 2>&1 || { echo "ERROR: Download Mode так и не появился"; exit 1; }
        sleep 1
        echo "устройство найдено — прошиваю"
    else
        echo "ERROR: телефон не в Download Mode (нет USB 04e8:685d)."
        echo
        dm_hint
        cat <<'EOF'

  Сессия Heimdall одноразовая: после любой команды (в т.ч. неудачной) телефон
  нужно перезагрузить и войти в Download Mode заново.

  Подсказка: ./scripts/flash-a41.sh --wait сам дождётся Download Mode.
EOF
        exit 1
    fi
fi

echo "разделы из PIT: --$P_BOOT  --${P_USER:-—}"
echo "boot.img:   $BOOT_IMG ($(du -h "$BOOT_IMG" | cut -f1))"
[ "${1:-}" != "--only-boot" ] && echo "rootfs.img: $ROOT_IMG ($(du -h "$ROOT_IMG" | cut -f1))"
echo "лог:        $LOG"
echo

# Сессия Heimdall одноразовая: после любой команды (в т.ч. неудачной) протокол
# закрывается и следующая команда падает с «Protocol initialisation failed».
# Достаточно дёрнуть USB-порт (USBDEVFS_RESET): загрузчик перечисляется заново
# тем же 04e8:685d и прошивать можно повторно, не отключая кабель.
usb_reset() {
    local dev
    dev=$(lsusb | awk '/04e8:685d/{gsub(":", "", $4); print $2"/"$4; exit}')
    [ -n "$dev" ] || return 1
    python3 - "$dev" <<'PY' 2>/dev/null
import fcntl, os, sys
fd = os.open("/dev/bus/usb/" + sys.argv[1], os.O_WRONLY)
fcntl.ioctl(fd, 0x5514)          # USBDEVFS_RESET
os.close(fd)
PY
    sleep 3
    lsusb -d 04e8:685d >/dev/null 2>&1
}

set +e
for attempt in 1 2; do
    heimdall flash "${ARGS[@]}" --no-reboot 2>&1 | tee "$LOG"
    RC=${PIPESTATUS[0]}
    [ "$RC" -eq 0 ] && break
    if [ "$attempt" -eq 1 ] && grep -q 'Protocol initialisation failed' "$LOG"; then
        echo
        echo "сессия израсходована — дёргаю USB-порт и пробую ещё раз"
        if usb_reset; then
            echo "устройство снова на связи, повтор прошивки"
        else
            echo "USB-порт не поднялся, повтор бессмысленен"
            break
        fi
    else
        break
    fi
done
set -e

echo
if [ "$RC" -eq 0 ]; then
    echo "OK: записано. Телефон остался в Download Mode (--no-reboot)."
    echo "Дальше: отключить кабель, Power ~10 с — загрузка в Debian."
    # Чем открыть консоль: picocom стоит не на каждой машине, screen — почти
    # всегда. Флаги у терминалов разные, поэтому подсказка по факту установки.
    if command -v picocom >/dev/null 2>&1; then
        echo "Консоль: sudo picocom -b 115200 /dev/ttyACM0   (выход Ctrl-A, Ctrl-X)"
    elif command -v screen >/dev/null 2>&1; then
        echo "Консоль: sudo screen /dev/ttyACM0 115200        (выход Ctrl-A, затем \\)"
    elif command -v minicom >/dev/null 2>&1; then
        echo "Консоль: sudo minicom -D /dev/ttyACM0 -b 115200 (выход Ctrl-A, X)"
    else
        echo "Консоль: sudo ./scripts/serial-log.sh           (лог в out/logs/serial.log)"
        echo "или поставить терминал: sudo apt install picocom"
    fi
else
    echo "FAILED (код $RC). Смотреть $LOG."
    echo "Если 'Protocol initialisation failed' — сессия израсходована:"
    echo "  Power ~10 с -> обе кнопки громкости + кабель -> короткое Vol Up -> повторить."
fi
exit "$RC"
