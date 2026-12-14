#!/bin/sh
# Первый старт: расширить файловую систему на весь раздел USERDATA,
# задать пароль root и подготовить ssh.
set -e
# Устройство rootfs берём из того, что реально смонтировано в / — не хардкодим
# номер раздела (при другой разметке resize2fs мог бы попасть не туда).
ROOTDEV=$(findmnt -no SOURCE / 2>/dev/null || true)
case "$ROOTDEV" in
    /dev/*) ;;
    *) ROOTDEV="" ;;
esac
[ -n "$ROOTDEV" ] || ROOTDEV=/dev/mmcblk0p52
CMDLINE=$(cat /proc/cmdline 2>/dev/null || true)

echo "[a41-firstboot] resize2fs $ROOTDEV"
if [ -b "$ROOTDEV" ]; then
    resize2fs "$ROOTDEV" || echo "[a41-firstboot] resize2fs не удался (продолжаем)"
else
    echo "[a41-firstboot] $ROOTDEV не блочное устройство — resize2fs пропущен"
fi

# Пароль root: из параметра ядра a41.rootpass=<...>, иначе значение по умолчанию.
ROOTPASS=$(echo " $CMDLINE " | sed -n 's/.* a41\.rootpass=\([^ ]*\).*/\1/p')
[ -n "$ROOTPASS" ] || ROOTPASS=a41
if [ "$(passwd -S root 2>/dev/null | awk '{print $2}')" != "P" ]; then
    echo "root:$ROOTPASS" | chpasswd && \
        echo "[a41-firstboot] пароль root: $ROOTPASS (смените: passwd)"
fi

ssh-keygen -A || true
/usr/bin/systemd-tmpfiles --create || true
touch /var/lib/a41-firstboot-done
echo "[a41-firstboot] готово: $(df -h / | tail -1)"
