#!/usr/bin/env bash
# Сборка stage-1 initramfs: busybox (static, aarch64) + init -> out/initramfs.cpio.gz
set -euo pipefail
cd "$(dirname "$0")/.."

# Экранный лог рисуется шрифтом font_vga_8x16, и a41_screenlog молча
# отбрасывает всё вне 0x20..0x7e (sl_puts: `ch <= ' ' || ch >= 0x7f`).
# Кириллица в UTF-8 — байты 0xD0/0xD1, т.е. русский текст на экране НЕ
# появляется: от строки остаются только ASCII-огрызки. Проверяем, что вне
# комментариев (после `#`) в init нет не-ASCII — иначе фото экрана будут
# нечитаемыми, и это выяснится только на телефоне.
if sed 's/#.*//' initramfs/init | grep -qP '[^\x00-\x7F]'; then
    echo "ERROR: в initramfs/init есть не-ASCII вне комментариев:"
    sed 's/#.*//' initramfs/init | grep -nP '[^\x00-\x7F]'
    echo "       Экранный шрифт (font_vga_8x16) не умеет кириллицу —"
    echo "       все сообщения на экран пишем по-английски."
    exit 1
fi

docker run --rm \
    -v "$PWD":/work \
    -w /work/initramfs \
    a41-builder bash -lc '
        set -euo pipefail
        export ARCH=arm64
        export CROSS_COMPILE=aarch64-linux-gnu-
        BB=busybox-1.36.1

        if [ ! -x "$BB/busybox" ]; then
            echo "=== сборка busybox (static, aarch64) ==="
            [ -f $BB.tar.bz2 ] || curl -fsSLO https://busybox.net/downloads/$BB.tar.bz2
            tar xf $BB.tar.bz2
            make -C $BB defconfig >/dev/null
            sed -i "s/^# CONFIG_STATIC.*/CONFIG_STATIC=y/" $BB/.config
            sed -i "s/^CONFIG_TC=y/# CONFIG_TC is not set/" $BB/.config
            make -C $BB -j"$(nproc)" >/dev/null
        fi

        echo "=== сборка initramfs ==="
        rm -rf rootfs
        mkdir -p rootfs/{bin,sbin,proc,sys,dev,etc,run,newroot,tmp}
        cp $BB/busybox rootfs/bin/busybox
        chmod +x rootfs/bin/busybox
        cp init rootfs/init
        chmod +x rootfs/init
        echo "a41" > rootfs/etc/hostname

        mkdir -p /work/out
        (cd rootfs && find . -print0 | cpio --null -o -H newc 2>/dev/null | gzip -9) > /work/out/initramfs.cpio.gz
        ls -lh /work/out/initramfs.cpio.gz
        file rootfs/bin/busybox
    '
