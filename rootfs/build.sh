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

# Файлы оверлея в git принадлежат uid сборщика (1000), а cp -a переносит и
# владельца, и групповые права каталогов на /etc и /usr. В образе всё должно
# принадлежать root:root: каталоги 755, исполняемые файлы 755, остальные 644.
( cd /work/rootfs/overlay && find . -mindepth 1 -print0 ) \
    | ( cd "$R" && xargs -0 -r chown -h 0:0 )
( cd /work/rootfs/overlay && find . -type d -print0 ) \
    | ( cd "$R" && xargs -0 -r chmod 0755 )
( cd /work/rootfs/overlay && find . -type f -perm /111 -print0 ) \
    | ( cd "$R" && xargs -0 -r chmod 0755 )
( cd /work/rootfs/overlay && find . -type f ! -perm /111 -print0 ) \
    | ( cd "$R" && xargs -0 -r chmod 0644 )

# /lib/firmware должен существовать всегда: в публичный образ кладутся
# бинарные firmware из out/stock-firmware (Wi-Fi/BT CONSYS, touch, NFC и др.).
install -d -m 755 "$R/lib/firmware"

# Firmware из стоковой прошивки (WIFI_RAM_CODE, ROM/MCU-патчи, WMT_SOC.cfg, ...).
# Готовится scripts/extract-stock-firmware.sh (см. docs/06-wifi.md).
# Публичный образ собирается с firmware; WITH_FIRMWARE=0 — минимальный вариант
# без firmware (Wi-Fi тогда не заведётся без ручного копирования).
if [ "${WITH_FIRMWARE:-1}" = "0" ]; then
    echo "  firmware CONSYS отключён (WITH_FIRMWARE=0) — без firmware"
elif [ -d /work/out/stock-firmware ] && [ -n "$(ls -A /work/out/stock-firmware 2>/dev/null)" ]; then
    mkdir -p "$R/lib/firmware"
    cp -a /work/out/stock-firmware/. "$R/lib/firmware"/
    # uid/gid сборщика и права из out/stock-firmware в образ не попадают
    chown -R 0:0 "$R/lib/firmware"
    find "$R/lib/firmware" -type d -exec chmod 0755 {} +
    find "$R/lib/firmware" -type f -exec chmod 0644 {} +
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
systemctl enable ssh chrony systemd-networkd a41-firstboot.service serial-getty@ttyGS0.service a41-wifi.service a41-wmt-launcher.service a41-upsd.service a41-screen.service a41-screeninfo.service
systemctl set-default multi-user.target
# wpa_supplicant.service из пакета — Type=dbus; dbus в минимальном образе нет,
# поэтому сервис падает. Wi-Fi поднимает a41-wifi.service напрямую
# (wpa_supplicant -i wlan0 ...), так что пакетный юнит маскируем.
systemctl mask wpa_supplicant.service
# каталог под профиль Wi-Fi (сам профиль в образ не входит — настраивается на устройстве)
install -d -m 755 /etc/wpa_supplicant
# Ресурс eMMC (docs/11-storage.md): никаких ежедневных фоновых задач, которые
# пишут на флеш. Обновления и бэкапы делаем вручную, когда это нужно.
systemctl mask apt-daily.timer apt-daily-upgrade.timer \
    dpkg-db-backup.timer e2scrub_all.timer
# systemd-backlight сохраняет actual_brightness (сырое значение таблицы панели,
# напр. 319 = HBM-буст) и при загрузке пишет его в brightness — экран загорается
# на ~87%. Яркость выставляет a41-screen.service (DIM=64 ≈ 25%), штатный сервис
# маскируем (docs/07-power.md, раздел про экран).
systemctl mask systemd-backlight@.service
# Журнал — только volatile (см. overlay journald.conf.d). Постоянный каталог
# журнала и установочные логи в образ не тащим.
rm -rf /var/log/journal
rm -f /var/log/bootstrap.log /var/log/dpkg.log /var/log/alternatives.log \
      /var/log/apt/*.log /var/log/apt/*.xz
install -d -m 755 /var/log /var/log/apt
install -d -m 1777 /tmp /var/tmp

# Не вшиваем в образ секреты и идентификаторы сборки: SSH host-ключи и
# machine-id должны генерироваться на устройстве при первом старте
# (a41-firstboot.sh делает ssh-keygen -A; systemd — machine-id-setup).
rm -f /etc/ssh/ssh_host_*
rm -f /etc/wpa_supplicant/wpa_supplicant-wlan0.conf
rm -f /var/lib/dbus/machine-id /var/lib/systemd/random-seed
: > /etc/machine-id
chmod 444 /etc/machine-id

apt-get clean
rm -rf /var/cache/apt/archives/*.deb /tmp/*

echo "=== проверка ==="
rc=0
for u in /etc/systemd/system/multi-user.target.wants/ssh.service \
         /etc/systemd/system/multi-user.target.wants/a41-firstboot.service \
         /etc/systemd/system/multi-user.target.wants/a41-wifi.service \
         /etc/systemd/system/multi-user.target.wants/a41-wmt-launcher.service \
         /etc/systemd/system/multi-user.target.wants/a41-upsd.service \
         /etc/systemd/system/multi-user.target.wants/a41-screen.service \
         /etc/systemd/system/multi-user.target.wants/a41-screeninfo.service \
         /etc/systemd/system/getty.target.wants/serial-getty@ttyGS0.service ; do
    if [ -L "$u" ] ; then echo "  ok: $u" ; else echo "  НЕ ВКЛЮЧЁН: $u" ; rc=1 ; fi
done
for f in /usr/local/sbin/a41-firstboot.sh /usr/local/sbin/a41-wifi-up.sh /usr/local/sbin/a41-wifi-setup.sh /usr/local/sbin/a41-screen.sh /usr/local/bin/a41-upsd /usr/local/bin/a41-screeninfo.pl ; do
    if [ -x "$f" ] ; then echo "  ok: $f (+x)" ; else echo "  НЕ ИСПОЛНЯЕМ: $f" ; rc=1 ; fi
done
[ -e /etc/a41-upsd.conf ] && echo "  ok: /etc/a41-upsd.conf" || { echo "  НЕТ /etc/a41-upsd.conf"; rc=1; }
echo "  default target: $(readlink -f /etc/systemd/system/default.target)"
[ -e /etc/resolv.conf ] && echo "  ok: /etc/resolv.conf"
[ -e /etc/systemd/network/20-lan.network ] && echo "  ok: /etc/systemd/network/20-lan.network"
if ls /etc/ssh/ssh_host_* >/dev/null 2>&1; then
    echo "  НЕ ОЧИЩЕНЫ: /etc/ssh/ssh_host_*"; rc=1
else
    echo "  ok: SSH host-ключей в образе нет"
fi
if [ -s /etc/machine-id ]; then
    echo "  НЕ ОЧИЩЕН: /etc/machine-id не пуст"; rc=1
else
    echo "  ok: /etc/machine-id пуст"
fi
[ ! -e /etc/wpa_supplicant/wpa_supplicant-wlan0.conf ] && echo "  ok: Wi-Fi профиля нет" || { echo "  НЕ ОЧИЩЕН: Wi-Fi профиль"; rc=1; }
if [ -d /lib/firmware ]; then
    echo "  ok: /lib/firmware"
else
    echo "  НЕТ КАТАЛОГА: /lib/firmware"; rc=1
fi
# Кнопку Power обрабатывает a41-powerkey.service; systemd-logind не должен
# выключать телефон своим HandlePowerKey=poweroff (docs/07-power.md).
if grep -q '^HandlePowerKey=ignore' /etc/systemd/logind.conf.d/10-a41-powerkey.conf 2>/dev/null; then
    echo "  ok: systemd-logind игнорирует Power (кнопку ведёт a41-powerkey)"
else
    echo "  НЕ НАСТРОЕН: /etc/systemd/logind.conf.d/10-a41-powerkey.conf"; rc=1
fi
if [ "$(readlink -f /etc/systemd/system/wpa_supplicant.service 2>/dev/null)" = "/dev/null" ]; then
    echo "  ok: wpa_supplicant.service замаскирован"
else
    echo "  НЕ ЗАМАСКИРОВАН: wpa_supplicant.service"; rc=1
fi
# Ресурс eMMC (docs/11-storage.md)
if grep -q '^Storage=volatile' /etc/systemd/journald.conf.d/10-a41-volatile.conf 2>/dev/null \
   && [ ! -d /var/log/journal ]; then
    echo "  ok: journald volatile, /var/log/journal отсутствует"
else
    echo "  НЕ НАСТРОЕН/НЕ ОЧИЩЕН: volatile-журнал (/var/log/journal)"; rc=1
fi
for u in apt-daily.timer apt-daily-upgrade.timer dpkg-db-backup.timer e2scrub_all.timer; do
    if [ "$(readlink -f "/etc/systemd/system/$u" 2>/dev/null)" = "/dev/null" ]; then
        echo "  ok: $u замаскирован"
    else
        echo "  НЕ ЗАМАСКИРОВАН: $u"; rc=1
    fi
done
if grep -q '^/dev/mmcblk0p52[[:space:]]*/[[:space:]]*ext4.*lazytime,commit=60' /etc/fstab \
   && grep -q '^tmpfs[[:space:]]*/tmp[[:space:]]' /etc/fstab \
   && grep -q '^tmpfs[[:space:]]*/var/tmp[[:space:]]' /etc/fstab; then
    echo "  ok: fstab (lazytime,commit=60 + tmpfs /tmp,/var/tmp)"
else
    echo "  НЕВЕРНЫЙ fstab (ожидаются lazytime,commit=60 и tmpfs /tmp,/var/tmp)"; rc=1
fi
if grep -q '^driftfile[[:space:]]*/run/chrony/' /etc/chrony/chrony.conf 2>/dev/null; then
    echo "  ok: chrony driftfile в /run"
else
    echo "  НЕ ПЕРЕНЕСЁН: chrony driftfile"; rc=1
fi
if [ "${WITH_FIRMWARE:-1}" = "0" ]; then
    if [ -z "$(ls -A /lib/firmware 2>/dev/null)" ]; then
        echo "  ok: /lib/firmware пуст (WITH_FIRMWARE=0)"
    else
        echo "  НЕ ОЧИЩЕН: в /lib/firmware есть файлы"; rc=1
    fi
else
    for f in WMT_SOC.cfg WIFI_RAM_CODE_soc1_0_1a_1.bin \
             soc1_0_ram_mcu_1a_1_hdr.bin soc1_0_patch_mcu_1a_1_hdr.bin \
             soc1_0_ram_bt_1a_1_hdr.bin soc1_0_ram_wifi_1a_1_hdr.bin ; do
        if [ -f "/lib/firmware/$f" ] ; then
            echo "  ok: /lib/firmware/$f"
        else
            echo "  НЕТ firmware: /lib/firmware/$f"; rc=1
        fi
    done
    echo "  firmware: $(ls /lib/firmware 2>/dev/null | wc -l) файлов в /lib/firmware"
fi
if [ -z "$(find /etc /usr/local /lib/firmware -xdev -uid +0 -print -quit 2>/dev/null)" ]; then
    echo "  ok: /etc, /usr/local и /lib/firmware принадлежат root"
else
    echo "  НЕ ОЧИЩЕНЫ владельцы в /etc, /usr/local или /lib/firmware:"
    find /etc /usr/local /lib/firmware -xdev -uid +0 2>/dev/null | head
    rc=1
fi
for d in /etc /usr /usr/local /lib/firmware; do
    m=$(stat -c %a "$d" 2>/dev/null || true)
    if [ "$m" = "755" ]; then
        echo "  ok: $d $m"
    else
        echo "  НЕВЕРНЫЕ ПРАВА: $d $m (ожидается 755)"; rc=1
    fi
done
exit $rc
EOS

docker run --rm \
    -v "$PWD":/work \
    -w /work/rootfs \
    -e MIRROR="$MIRROR" \
    -e WITH_FIRMWARE="${WITH_FIRMWARE:-1}" \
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
