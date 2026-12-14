#!/usr/bin/env python3
"""Проверка целостности Samsung `*.tar.md5`.

Формат: tar (с паддингом) + последняя строка вида
`<32 hex>  <имя>.tar`, где хеш посчитан по всему tar без этой строки.
Поэтому `md5sum -c` на таком файле ругается («improperly formatted»,
лидирующий пробел в имени) — считаем сами.

Использование:
    python3 scripts/verify-tarmd5.py stock/AP_A415FXXS8DXE2_....tar.md5
"""
import hashlib
import os
import re
import sys

LINE = re.compile(rb"([0-9a-fA-F]{32})\s+(\S.*?)\s*$")


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    path = sys.argv[1]
    size = os.path.getsize(path)

    with open(path, "rb") as f:
        f.seek(max(0, size - 512))
        tail = f.read()

    m = LINE.search(tail)
    if not m:
        sys.exit(f"не найден md5-хвост в последних байтах {path}")
    want, name = m.group(1).decode(), m.group(2).decode()
    body = size - (len(tail) - m.start())

    print(f"файл:     {path}")
    print(f"размер:   {size} байт (tar {body}, хвост {size - body})")
    print(f"в хвосте: {want}  {name}")

    h = hashlib.md5()
    left = body
    with open(path, "rb") as f:
        while left:
            chunk = f.read(min(1 << 20, left))
            if not chunk:
                break
            h.update(chunk)
            left -= len(chunk)
    got = h.hexdigest()

    if got == want.lower():
        print(f"md5:      {got}\nРЕЗУЛЬТАТ: OK — tar цел, хвост совпал")
        return 0
    print(f"md5:      {got}\nРЕЗУЛЬТАТ: НЕ СОВПАЛО — файл битый/недокачан")
    return 1


if __name__ == "__main__":
    sys.exit(main())
