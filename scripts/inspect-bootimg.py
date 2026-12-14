#!/usr/bin/env python3
"""Разбор AOSP boot.img (header v2), собранного scripts/pack-bootimg.sh.

Показывает cmdline, размеры и md5 ядра/ramdisk, а также сверяет их с
out/Image.gz и out/initramfs.cpio.gz — чтобы не прошивать образ, собранный
из не тех файлов (частый источник «на телефоне всё ещё старый код»).

    ./scripts/inspect-bootimg.py out/boot-diag.img
    ./scripts/inspect-bootimg.py              # по умолчанию out/boot.img
"""
import hashlib
import os
import struct
import sys

# смещения в boot_img_hdr_v2
MAGIC_OFF = 0x00
KERNEL_SIZE_OFF = 0x08
RAMDISK_SIZE_OFF = 0x10
PAGE_SIZE_OFF = 0x24
CMDLINE_OFF = 0x40
CMDLINE_MAX = 512
HEADER_V2_SIZES = 1660


def md5(data):
    return hashlib.md5(data).hexdigest()


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else 'out/boot.img'
    if not os.path.isfile(path):
        sys.exit(f'ERROR: нет файла {path}')

    data = open(path, 'rb').read()
    magic = data[MAGIC_OFF:MAGIC_OFF + 8]
    if magic != b'ANDROID!':
        sys.exit(f'ERROR: {path} — не boot.img (magic={magic!r})')

    ksize, _, rsize, _ = struct.unpack_from('<IIII', data, KERNEL_SIZE_OFF)
    page = struct.unpack_from('<I', data, PAGE_SIZE_OFF)[0]
    cmdline = data[CMDLINE_OFF:CMDLINE_OFF + CMDLINE_MAX].split(b'\0')[0]
    cmdline = cmdline.decode(errors='replace')
    header_size = struct.unpack_from('<I', data, 0x14c)[0] if len(data) > 0x150 else 0
    if header_size not in (0, HEADER_V2_SIZES):
        print(f'ВНИМАНИЕ: header_size={header_size}, ожидался {HEADER_V2_SIZES}')

    def pages(n):
        return (n + page - 1) // page * page

    kernel = data[page:page + ksize]
    ramdisk = data[page + pages(ksize):page + pages(ksize) + rsize]

    print(f'образ        : {path} ({len(data)} байт)')
    print(f'md5          : {md5(data)}')
    print(f'pagesize     : {page}, kernel {ksize} Б, ramdisk {rsize} Б')
    print(f'kernel md5   : {md5(kernel)}')
    print(f'ramdisk md5  : {md5(ramdisk)}')
    print(f'cmdline      : {cmdline}')

    for what, fname, blobi in (('ядро', 'out/Image.gz', kernel),
                               ('initramfs', 'out/initramfs.cpio.gz', ramdisk)):
        if not os.path.isfile(fname):
            print(f'сверка {what:9s}: {fname} нет — пропуск')
            continue
        same = md5(open(fname, 'rb').read()) == md5(blobi)
        print(f'сверка {what:9s}: {"совпадает" if same else "НЕ СОВПАДАЕТ"} ({fname})')

    if 'a41.debug' in cmdline:
        print('режим        : a41.debug → initramfs не уходит в rootfs, шелл на ttyGS0')
    if 'a41screenlog=text' in cmdline:
        print('экран        : a41screenlog=text → только текст белым по чёрному')
    elif 'a41screenlog=static' in cmdline:
        print('экран        : a41screenlog=static → один кадр, без page flip')
    if 'a41nscreenlog' in cmdline:
        print('экран        : a41nscreenlog → рисует только fbcon, наш лог выключен')
    print('флаги        : ' + ', '.join(
        f for f in ('console=ttyGS0', 'a41.net=rndis', 'initcall_debug', 'ignore_loglevel')
        if f in cmdline) or 'флаги        : —')


if __name__ == '__main__':
    main()
