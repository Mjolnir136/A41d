#!/usr/bin/env bash
# Сборка Debian 12 (bookworm) arm64 rootfs -> out/rootfs.img (ext4).
# Требует binfmt для arm64 (скрипт регистрирует его через tonistiigi/binfmt).
set -euo pipefail
cd "$(dirname "$0")/.."

MIRROR="${MIRROR:-http://deb.debian.org/debian}"
IMG_SIZE="${IMG_SIZE:-2G}"

echo "=== binfmt: регистрация arm64 (qemu-user) ==="
docker run --privileged --rm tonistiigi/binfmt --install arm64

# Стадии сборки пишем в отдельные файлы, чтобы не экранировать кавычки в docker -lc.
cat > rootfs/_stage1.sh <<'EOS'
set -euo pipefail
R=rootfs.dir

# wget без таймаутов может висеть вечно на одном пакете (наблюдалось)
printf "timeout = 30\nread_timeout = 30\nwaitretry = 3\ntries = 5\n" > /etc/wgetrc

for attempt in 1 2 3; do
    rm -rf "$R"
    echo "=== debootstrap stage 1 (попытка $attempt) ==="
    debootstrap --arch=arm64 --foreign --variant=minbase \
        --include=systemd-sysv,udev,ifupdown,iproute2,openssh-server,chrony,ca-certificates,curl,sudo,less,nano,htop,rsync,e2fsprogs,usbutils,kmod,wpasupplicant,iw \
        bookworm "$R" "$MIRROR" && break
    echo "!!! попытка $attempt не удалась"
    sleep 3
done
[ -d "$R/debootstrap" ] || { echo "debootstrap не удался"; exit 1; }

echo "=== debootstrap stage 2 ==="
chroot "$R" /debootstrap/debootstrap --second-stage

echo "=== оверлей ==="
cp -a /work/rootfs/overlay/. "$R"/

# Firmware CONSYS (WIFI_RAM_CODE, ROM-патчи, WMT_SOC.cfg) из стоковой прошивки.
# Готовится scripts/extract-stock-firmware.sh (см. docs/06-wifi.md).
if [ -d /work/out/stock-firmware ] && [ -n "$(ls -A /work/out/stock-firmware 2>/dev/null)" ]; then
    mkdir -p "$R/lib/firmware"
    cp -a /work/out/stock-firmware/. "$R/lib/firmware"/
    echo "  firmware CONSYS: $(ls "$R/lib/firmware" | wc -l) файлов"
else
    echo "  firmware CONSYS нет (scripts/extract-stock-firmware.sh) — Wi-Fi не заведётся"
fi

# Модули ядра: всё, что ядро собрало как модуль (out/modules/lib/modules/<ver>),
# должно оказаться в образе — иначе на телефоне /lib/modules пуст и драйвер,
# собранный как модуль, просто не загрузится. Сейчас (v18/v19) весь нужный
# набор вкомпилирован в Image.gz и *.ko нет — шаг тогда честно пропускается.
# Метаданные (modules.dep и т.п.) уже посчитаны modules_install на хосте,
# поэтому depmod в образе не требуется; симлинки build/source на дерево
# исходников хоста убираем — в образе они висят в пустоту.
nmod=$(find /work/out/modules/lib/modules -name '*.ko' 2>/dev/null | wc -l)
if [ "$nmod" -gt 0 ]; then
    mkdir -p "$R/lib/modules"
    cp -a /work/out/modules/lib/modules/. "$R/lib/modules/"
    rm -f "$R"/lib/modules/*/build "$R"/lib/modules/*/source
    echo "  модулей в образ: $nmod"
else
    echo "  модулей нет (всё вкомпилировано в Image.gz) — шаг пропущен"
fi

echo "=== настройка системы ==="
install -m 0755 /work/rootfs/_stage2.sh "$R/tmp/_stage2.sh"
chroot "$R" /tmp/_stage2.sh
rm -f "$R/tmp/_stage2.sh"

du -sh "$R"
EOS

cat > rootfs/_stage2.sh <<'EOS'
#!/bin/bash
# Выполняется внутри rootfs (chroot).
set -e
ln -sf /usr/share/zoneinfo/Europe/Moscow /etc/localtime
echo a41 > /etc/hostname
grep -q '127.0.1.1 a41' /etc/hosts || echo '127.0.1.1 a41' >> /etc/hosts
systemctl enable ssh chrony systemd-networkd a41-firstboot.service serial-getty@ttyGS0.service a41-wifi.service a41-wmt-launcher.service
systemctl set-default multi-user.target
# каталог под профиль Wi-Fi (сам профиль в образ не входит — настраивается на устройстве)
install -d -m 755 /etc/wpa_supplicant
apt-get clean
rm -rf /var/cache/apt/archives/*.deb /tmp/*

echo "=== проверка ==="
rc=0
for u in /etc/systemd/system/multi-user.target.wants/ssh.service \
         /etc/systemd/system/multi-user.target.wants/a41-firstboot.service \
         /etc/systemd/system/multi-user.target.wants/a41-wifi.service \
         /etc/systemd/system/multi-user.target.wants/a41-wmt-launcher.service \
         /etc/systemd/system/getty.target.wants/serial-getty@ttyGS0.service ; do
    if [ -L "$u" ] ; then echo "  ok: $u" ; else echo "  НЕ ВКЛЮЧЁН: $u" ; rc=1 ; fi
done
for f in /usr/local/sbin/a41-firstboot.sh /usr/local/sbin/a41-wifi-up.sh /usr/local/sbin/a41-wifi-setup.sh ; do
    if [ -x "$f" ] ; then echo "  ok: $f (+x)" ; else echo "  НЕ ИСПОЛНЯЕМ: $f" ; rc=1 ; fi
done
echo "  default target: $(readlink -f /etc/systemd/system/default.target)"
[ -e /etc/resolv.conf ] && echo "  ok: /etc/resolv.conf"
[ -e /etc/systemd/network/20-lan.network ] && echo "  ok: /etc/systemd/network/20-lan.network"
exit $rc
EOS

docker run --rm \
    -v "$PWD":/work \
    -w /work/rootfs \
    -e MIRROR="$MIRROR" \
    a41-builder bash /work/rootfs/_stage1.sh


echo "=== образ ext4 (mkfs.ext4 -d, без root) ==="
rm -f out/rootfs.img
docker run --rm -v "$PWD":/work -w /work a41-builder bash -lc "
    truncate -s $IMG_SIZE /work/out/rootfs.img
    mkfs.ext4 -q -F -b 4096 -L a41root -d /work/rootfs/rootfs.dir /work/out/rootfs.img
    e2fsck -fn /work/out/rootfs.img >/dev/null && echo 'fsck OK'
    ls -lh /work/out/rootfs.img
    du -h --apparent-size /work/out/rootfs.img; du -h /work/out/rootfs.img
"
