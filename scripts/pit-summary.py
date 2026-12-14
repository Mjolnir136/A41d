#!/usr/bin/env python3
"""Разбор вывода `heimdall print-pit` в таблицу разделов.

Использование:
    heimdall print-pit --no-reboot > out/logs/pit.txt
    python3 scripts/pit-summary.py out/logs/pit.txt [--all]

Без --all печатает только разделы, которые нас касаются (Samsung Galaxy A41,
MT6768): BOOT/USERDATA/SUPER/EFS и т.п.
"""
import re
import sys

# Разделы, которые важны для проекта (порядок = порядок вывода).
KEY = [
    "BOOT", "DTBO", "VBMETA", "VBMETA_SAMSUNG", "USERDATA", "SUPER",
    "EFS", "SEC_EFS", "METADATA", "MD_UDC", "CACHE", "PARAM",
    "PRELOADER", "LK", "TZ", "MD1IMG", "SCP1", "SCP2", "SSPM1", "SPMFW",
]

FIELDS = {
    "Identifier": r"^Identifier:\s*(\d+)",
    "offset": r"^Partition Block Size/Offset:\s*(\d+)",
    "count": r"^Partition Block Count:\s*(\d+)",
    "name": r"^Partition Name:\s*(\S+)",
    "file": r"^Flash Filename:\s*(\S*)",
}


def parse(path):
    entries, cur = [], {}
    with open(path, errors="replace") as f:
        for line in f:
            line = line.strip()
            if line.startswith("--- Entry"):
                cur = {}
                continue
            for key, rx in FIELDS.items():
                m = re.match(rx, line, re.IGNORECASE)
                if m:
                    cur[key] = m.group(1)
                    break
            if "name" in cur:          # имя печатается последним в записи
                entries.append(cur)
                cur = {}
    out = []
    for e in entries:
        try:
            out.append({
                "name": e["name"],
                "id": int(e.get("Identifier", -1)),
                "offset": int(e.get("offset", 0)) * 512,
                "size": int(e.get("count", 0)) * 512,
                "file": e.get("file", ""),
            })
        except ValueError:
            continue
    return out


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    path = sys.argv[1]
    show_all = "--all" in sys.argv[2:]
    parts = parse(path)
    by_name = {p["name"]: p for p in parts}

    sel = parts if show_all else [p for p in parts if p["name"].upper() in KEY]
    sel.sort(key=lambda p: (KEY.index(p["name"].upper())
                            if p["name"].upper() in KEY else 99))

    print(f"{'partition':16} {'pit_id':>6} {'offset':>13} {'size':>10} {'mmcblk0p?':>10}")
    for p in sel:
        mb = p["size"] / 2**20
        guess = f"p{p['id']}" if p["id"] > 0 else "?"
        print(f"{p['name']:16} {p['id']:6} {p['offset']:13} {mb:9.1f}M {guess:>10}")

    total = sum(p["size"] for p in parts)
    print(f"\nразделов: {len(parts)}   суммарно: {total / 2**30:.1f} GiB")

    # сверка с тем, что прошито в cmdline
    ud = by_name.get("USERDATA") or by_name.get("userdata")
    if ud:
        print(f"\nUSERDATA: pit_id={ud['id']} -> /dev/block/mmcblk0p{ud['id']} "
              f"(флаг: --{ud['name']})")
    boot = by_name.get("BOOT") or by_name.get("boot")
    if boot:
        print(f"BOOT:     pit_id={boot['id']}  размер {boot['size'] / 2**20:.1f} MiB "
              f"(флаг: --{boot['name']})")

    # Heimdall сверяет имена разделов с PIT строго по регистру: на этом Samsung'е
    # они в нижнем регистре, поэтому --BOOT даёт «Partition "BOOT" does not exist».
    cases = {p["name"] for p in parts}
    if cases and all(n == n.lower() for n in cases):
        print("\nвсе имена в PIT в нижнем регистре -> в heimdall писать "
              "--boot / --userdata, не --BOOT")


if __name__ == "__main__":
    main()
