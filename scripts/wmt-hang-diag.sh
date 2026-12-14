#!/bin/sh
# Диагностика зависания WMT/CONSYS: запускает триггер и, если он не вернулся
# за TIMEOUT секунд, сбрасывает в ramoops стеки всех задач и уводит ядро в панику.
# После перезагрузки лог читается из /sys/fs/pstore/console-ramoops*.
#
#   sh /tmp/wmt-hang-diag.sh            # TIMEOUT=40 по умолчанию
#   TIMEOUT=60 sh /tmp/wmt-hang-diag.sh
#
# Требуется: kernel.panic=10 (перезагрузка после паники), ramoops (есть в DT).
set -u

TIMEOUT=${TIMEOUT:-40}
TRIG=${TRIG:-/tmp/wmtbringup.pl}

echo "=== diag: trigger=$TRIG timeout=${TIMEOUT}s"
echo 10 > /proc/sys/kernel/panic 2>/dev/null && echo "panic=10 ok"
# Полный лог в консоль (на экране будет видно, где остановились)
echo 8 > /proc/sys/kernel/printk 2>/dev/null && echo "loglevel=8 ok"
rm -f /tmp/wmt.done

(
    sleep "$TIMEOUT"
    if [ -f /tmp/wmt.done ]; then
        echo "=== diag: триггер завершился сам, sysrq не нужен"
        exit 0
    fi
    echo "=== diag: триггер не вернулся за ${TIMEOUT}s -> sysrq t + c"
    echo t > /proc/sysrq-trigger
    sleep 3
    sync
    echo c > /proc/sysrq-trigger
) &
WATCHDOG=$!

perl "$TRIG"
rc=$?
touch /tmp/wmt.done
echo "=== diag: триггер вернул $rc"
kill "$WATCHDOG" 2>/dev/null
echo "=== diag: готово, паники не было"
