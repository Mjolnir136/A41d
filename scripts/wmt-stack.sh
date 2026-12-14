#!/bin/sh
# Узнать, где именно висит DO_MODULE_INIT (WMT/CONSYS), не роняя устройство:
# триггер запускается в фоне, через паузу читаем /proc/<pid>/{status,wchan,stack}.
# Требуется CONFIG_STACKTRACE=y (есть) — паника/ramoops не нужны.
#
#   sh /tmp/wmt-stack.sh                  # trigger=/tmp/wmtbringup.pl, wait=20s
#   TRIG=/tmp/wmtbringup.pl WAIT=30 sh /tmp/wmt-stack.sh
set -u

TRIG=${TRIG:-/tmp/wmtbringup.pl}
WAIT=${WAIT:-20}
OUT=${OUT:-/tmp/wmt-stack.txt}

: > "$OUT"
log() { echo "$@" | tee -a "$OUT"; }

log "=== wmt-stack: $TRIG, ждём ${WAIT}s"
log "--- до запуска:"

# Ищем поток, застрявший в D-состоянии (D = uninterruptible sleep)
dstate() {
    for t in /proc/[0-9]*/task/[0-9]*; do
        st=$(sed -n 's/^State:\s*//p' "$t/status" 2>/dev/null)
        case "$st" in D*) printf '%s %s\n' "$t" "$st" ;; esac
    done
}

log "D-state до: [$(dstate | tr '\n' ' ')]"

perl "$TRIG" > /tmp/wmt-trigger.log 2>&1 &
TPID=$!
log "--- триггер pid=$TPID запущен в фоне"
sleep "$WAIT"

if ! kill -0 "$TPID" 2>/dev/null; then
    log "--- триггер УСПЕЛ завершиться за ${WAIT}s, вывод:"
    tail -20 /tmp/wmt-trigger.log | tee -a "$OUT"
    exit 0
fi

log "--- триггер ЖИВ через ${WAIT}s -> снимаем состояние"
for t in /proc/$TPID/task/*; do
    tid=$(basename "$t")
    log ""
    log "== task $tid  ($(cat "$t/comm" 2>/dev/null))"
    log "   state : $(sed -n 's/^State:\s*//p' "$t/status" 2>/dev/null)"
    log "   wchan : $(cat "$t/wchan" 2>/dev/null)"
    log "   syscall: $(cat "$t/syscall" 2>/dev/null)"
    log "   stack :"
    sed 's/^/     /' "$t/stack" 2>>"$OUT" | tee -a "$OUT"
done

log ""
log "--- другие D-state потоки (ядро/драйверы):"
for t in $(dstate | awk '{print $1}'); do
    log "  $t $(cat "$t/comm" 2>/dev/null): $(cat "$t/wchan" 2>/dev/null)"
    sed 's/^/     /' "$t/stack" 2>/dev/null | tee -a "$OUT"
done

log ""
log "--- dmesg (последние WMT/consys строки):"
dmesg | grep -aiE 'wmt|consys|conninfra|connadp|mt66|firmware' | tail -30 | tee -a "$OUT"
log "=== готово, полный отчёт: $OUT"
