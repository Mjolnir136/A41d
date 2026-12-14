#!/usr/bin/env python3
"""Держит USB-консоль телефона (CDC ACM) открытой и раздаёт её командам.

Зачем это нужно, а не `cat`/`picocom`:

* `ttyGS0` на телефоне живёт, пока порт открыт на хосте. Как только хост
  закрывает порт, gadget делает `gs_close` → на телефоне это hangup: `agetty`
  получает SIGHUP и умирает, а `printk` в закрытый tty просто выбрасывается.
  После этого консоль молчит (`TIOCMGET` без DCD), и оживить её можно только
  перезагрузкой. Проверено на v18: закрыл порт (`pkill` логгера) — консоль
  умерла навсегда, хотя система работала.
* Поэтому порт открывается **один раз** и не закрывается. Команды приходят
  через именованный канал (FIFO), вывод пишется в лог-файл, так что консоль
  одновременно и «живая», и логируется, и управляемая.

Использование:

    ./scripts/acm-console.py &                       # порт + FIFO + лог по умолчанию
    printf 'id\\r' > /tmp/a41-acm-in                  # отправить строку в консоль
    tail -f out/logs/acm-console.log                 # смотреть вывод

Параметры: --dev auto|/dev/ttyACM0 --log out/logs/acm-console.log --fifo /tmp/a41-acm-in
           --baud 115200 (порт CDC ACM скорость игнорирует, но stty нужен).

Скрипт сам пережидает пропадание устройства (прошивка, ребут): ждёт появления
порта, открывает заново и пишет в лог маркер `--- переподключение ---`.
По умолчанию `--dev auto`: порт ищется как `/dev/ttyACM*`, потому что номер
после ребута/перепрошивки меняется (`ttyACM0` → `ttyACM1`, если старый узел
ещё не убран). Если ACM-портов несколько, выбирается тот, чей USB-гаджет —
наш (`1d6b:0104`), иначе первый по порядку.
"""

import argparse
import errno
import glob
import os
import select
import sys
import termios
import time

READ_CHUNK = 4096
GADGET_VID_PID = ("1d6b", "0104")   # Linux Foundation Multifunction Composite Gadget


def find_dev(want):
    """Путь к порту телефона: явный `--dev` или автопоиск по /dev/ttyACM*."""
    if want and want != "auto":
        return want if os.path.exists(want) else None
    cands = sorted(glob.glob("/dev/ttyACM*"))
    if not cands:
        return None
    if len(cands) > 1:
        for path in cands:
            base = path.rsplit("/", 1)[-1]
            sysdir = "/sys/class/tty/%s/device/.." % base
            try:
                with open(os.path.join(sysdir, "idVendor")) as fh:
                    vid = fh.read().strip()
                with open(os.path.join(sysdir, "idProduct")) as fh:
                    pid = fh.read().strip()
            except OSError:
                continue
            if (vid, pid) == GADGET_VID_PID:
                return path
    return cands[0]


def log_line(fh, text):
    fh.write(text)
    fh.flush()


def open_port(path, baud):
    """Открыть порт в raw-режиме. Бросает OSError, если устройства нет."""
    fd = os.open(path, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    speed = getattr(termios, "B%d" % baud, termios.B115200)
    iflag, oflag, cflag, lflag, _ispeed, _ospeed, cc = termios.tcgetattr(fd)
    iflag &= ~(termios.IGNBRK | termios.BRKINT | termios.PARMRK | termios.ISTRIP
               | termios.INLCR | termios.IGNCR | termios.ICRNL | termios.IXON)
    oflag &= ~termios.OPOST
    lflag &= ~(termios.ECHO | termios.ECHONL | termios.ICANON | termios.ISIG
               | termios.IEXTEN)
    cflag &= ~(termios.CSIZE | termios.PARENB)
    cflag |= termios.CS8 | termios.CREAD | termios.CLOCAL
    cc = list(cc)
    cc[termios.VMIN] = 1
    cc[termios.VTIME] = 0
    termios.tcsetattr(fd, termios.TCSANOW, [iflag, oflag, cflag, lflag, speed, speed, cc])
    return fd


def open_fifo(path):
    """Открыть FIFO на чтение без блокировки; None, если писателей нет."""
    try:
        return os.open(path, os.O_RDONLY | os.O_NONBLOCK)
    except OSError:
        return None


def main():
    ap = argparse.ArgumentParser(description="USB-консоль телефона: порт + FIFO + лог")
    ap.add_argument("--dev", default="auto",
                    help="путь к порту или auto — искать /dev/ttyACM* (по умолчанию)")
    ap.add_argument("--log", default="out/logs/acm-console.log")
    ap.add_argument("--fifo", default="/tmp/a41-acm-in")
    ap.add_argument("--baud", type=int, default=115200)
    args = ap.parse_args()

    if not os.path.exists(args.fifo):
        os.mkfifo(args.fifo, 0o666)
    os.makedirs(os.path.dirname(args.log) or ".", exist_ok=True)
    logf = open(args.log, "ab", buffering=0)

    fd = None
    fifo = open_fifo(args.fifo)
    log_line(logf, ("--- %s старт, жду порт (%s) ---\n"
                    % (time.strftime("%H:%M:%S"), args.dev)).encode())

    try:
        while True:
            if fd is None:
                dev = find_dev(args.dev)
                if dev is None:
                    time.sleep(1.0)
                    if fifo is None:
                        fifo = open_fifo(args.fifo)
                    continue
                try:
                    fd = open_port(dev, args.baud)
                except OSError as exc:
                    if exc.errno not in (errno.ENOENT, errno.EACCES, errno.EIO, errno.EBUSY):
                        raise
                    fd = None
                    time.sleep(1.0)
                    continue
                log_line(logf, ("--- %s %s открыт ---\n"
                                % (time.strftime("%H:%M:%S"), dev)).encode())
            if fifo is None:
                fifo = open_fifo(args.fifo)

            rlist = [x for x in (fd, fifo) if x is not None]
            if not rlist:
                time.sleep(0.5)
                continue
            try:
                ready, _, _ = select.select(rlist, [], [], 1.0)
            except InterruptedError:
                continue

            if fd is not None and fd in ready:
                try:
                    data = os.read(fd, READ_CHUNK)
                except OSError as exc:
                    if exc.errno in (errno.EIO, errno.ENODEV, errno.EBADF):
                        log_line(logf, ("--- %s порт пропал, жду ---\n"
                                        % time.strftime("%H:%M:%S")).encode())
                        os.close(fd)
                        fd = None
                    continue
                if data:
                    logf.write(data)
                elif fd is not None:
                    pass

            if fifo is not None and fifo in ready:
                try:
                    chunk = os.read(fifo, READ_CHUNK)
                except OSError:
                    chunk = b""
                if not chunk:                       # писатель закрыл FIFO
                    os.close(fifo)
                    fifo = open_fifo(args.fifo)
                    continue
                if fd is None:
                    log_line(logf, "--- команда отброшена: порт не открыт ---\n".encode())
                    continue
                # \n -> \r: getty/шелл ждут возврат каретки
                payload = chunk.replace(b"\n", b"\r")
                try:
                    while payload:
                        wrote = os.write(fd, payload)
                        payload = payload[wrote:]
                except OSError:
                    pass
    except KeyboardInterrupt:
        pass
    finally:
        log_line(logf, ("--- %s остановлен ---\n"
                        % time.strftime("%H:%M:%S")).encode())
        if fd is not None:
            os.close(fd)
        logf.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
