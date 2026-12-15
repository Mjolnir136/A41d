# Фаза 3 — rootfs Debian 12 (bookworm) arm64

> Актуально на 2026-12-14: образ проверен на устройстве — Debian 12 загружается
> с `userdata`, работают SSH по USB-RNDIS, Wi-Fi (профиль настраивается после
> прошивки), USB-хост/Ethernet и возврат к ПК.

Задача: получить `out/rootfs.img` — ext4-образ Debian, который монтируется как `/`
после `switch_root` из initramfs и поднимает SSH через USB-сеть.

## Что внутри

`debootstrap --variant=minbase` (только essential) + явный список пакетов:

| Пакет | Зачем |
|---|---|
| `systemd-sysv`, `udev` | init, управление устройствами |
| `ifupdown`, `iproute2` | базовая сеть (`ip`, `/etc/network`) |
| `openssh-server` | единственный способ войти в headless-систему |
| `chrony` | NTP (заменяет `systemd-timesyncd`, они конфликтуют) |
| `ca-certificates`, `curl` | HTTPS, apt по https |
| `sudo`, `less`, `nano`, `htop`, `rsync` | обычный набор для сервера |
| `e2fsprogs` | `resize2fs` при первом старте |
| `usbutils`, `kmod` | `lsusb`, `modprobe` |

`systemd-timesyncd` **не** ставится: `chrony` его конфликтует и вытесняет.

## Оверлей (`rootfs/overlay/`)

Копируется поверх debootstrap-дерева:

| Файл | Что делает |
|---|---|
| `etc/fstab` | `/dev/mmcblk0p52 / ext4 rw,noatime,lazytime,commit=60,errors=remount-ro`; `tmpfs` для `/tmp` (256 МБ) и `/var/tmp` (128 МБ) — ресурс eMMC, см. `docs/11-storage.md` |
| `etc/systemd/journald.conf.d/10-a41-volatile.conf` | журнал только в RAM (`Storage=volatile`, лимит 32 МБ), без записи в `/var/log/journal` |
| `etc/chrony/chrony.conf` | `driftfile` в `/run/chrony` (tmpfs), чтобы не писать на eMMC |
| `etc/resolv.conf` | статические DNS (`1.1.1.1`, `8.8.8.8`); DHCP-DNS не применяется |
| `etc/systemd/network/20-lan.network` | DHCP + `RouteMetric=100` для USB-Ethernet (`eth*`/`enx*`/`usb*`) — основной маршрут, Wi-Fi остаётся резервом |
| `etc/systemd/network/25-usb0.network` | usb-netdev = `172.16.42.2/24`: `[Match] Name=rndis0 usb*` (на этом ядре RNDIS-netdev называется `rndis0`, не `usb0`) |
| `etc/systemd/network/25-wlan0.network` | `DHCP=yes` для `wlan0` |
| `etc/ssh/sshd_config.d/10-a41.conf` | `PermitRootLogin yes`, `PasswordAuthentication yes` |
| `etc/systemd/system/a41-firstboot.service` | one-shot на первый старт |
| `usr/local/sbin/a41-firstboot.sh` | `resize2fs` + пароль root + `ssh-keygen -A` |
| `etc/a41-rootfs` | маркер: по нему initramfs находит раздел с rootfs |
| `usr/local/bin/a41-powerkey.pl` | демон кнопки Power: evdev `KEY_POWER` → короткое нажатие переключает экран (`a41-screen.sh toggle`), удержание → `systemctl poweroff` (см. `docs/07-power.md`) |
| `usr/local/sbin/a41-screen.sh` + `etc/systemd/system/a41-screen.service` (включён в `multi-user.target.wants/`) | экран: `on`/`off`/`toggle` через `fb0/blank` (0/4) и яркость `DIM=64` (~25%); на загрузке ставит яркость и гасит дисплей (OLED не жжётся логом; см. `docs/07-power.md`) |
| `usr/local/bin/a41-wmt-launcher.pl` + `etc/systemd/system/a41-wmt-launcher.service` | userspace-лаунчер WMT/CONSYS (ROM/MCU-патчи, STP/BTIF) |
| `usr/local/sbin/a41-wifi-up.sh` + `etc/systemd/system/a41-wifi.service` | power-on `wlan0`, RF-калибровка, `wpa_supplicant` при наличии профиля сети |
| `usr/local/sbin/a41-wifi-setup.sh` | настройка Wi-Fi-профиля на устройстве после прошивки |
| `etc/systemd/system/a41-powerkey.service` + `.../multi-user.target.wants/` | unit демона, включён в `multi-user.target` |
| `usr/local/bin/a41-upsd` + `etc/a41-upsd.conf` + `etc/systemd/system/a41-upsd.service` (включён в `multi-user.target.wants/`) | UPS-демон батареи: температурный стоп/аварийный `poweroff` при перегреве и низком заряде на батарее (см. `docs/07-power.md`) |
| `usr/local/bin/a41-screeninfo.pl` + `etc/systemd/system/a41-screeninfo.service` (включён в `multi-user.target.wants/`) | строки состояния на экран через `/dev/kmsg` уровнем `<2>`: сеть/IP (`a41: net wlan0 up 192.168.1.57`) и батарея (`a41: bat 93% Not charging 26.9C`) раз в 300 с и при смене режима (см. `docs/07-power.md`, `docs/02-kernel.md`) |

## Вход в систему

После первой загрузки:

- **консоль:** `ttyGS0` (USB ACM) — `serial-getty@ttyGS0.service` включён, вход `root`;
- **SSH:** `ssh root@172.16.42.2` (хост в USB-сети обычно `172.16.42.1`).

Пароль root задаёт `a41-firstboot.sh`: берётся из параметра ядра `a41.rootpass=...`,
если его нет — **`a41`**. Сменить сразу после входа:

```bash
passwd
```

> ⚠️ Дефолтный пароль — осознанный компромисс: система поднимается без экрана и без
> возможности ввести что-то заранее. После настройки ключей выключите пароли в
> `/etc/ssh/sshd_config.d/10-a41.conf` (`PasswordAuthentication no`) и добавьте
> `~/.ssh/authorized_keys`.

В Debian 12 нет `/etc/securetty`, а `pam_securetty` не входит в стек `login` —
поэтому root спокойно логинится на `ttyGS0` (проверено по образу).

## Проверено на телефоне (v18)

Образ на `mmcblk0p52` уже прошит и проверен из отладочного initramfs v18
(живой шелл на `ttyGS0`, `scripts/acm-probe.sh`):

```
/ # blkid /dev/mmcblk0p52
/dev/mmcblk0p52: LABEL="a41root" UUID="<UUID>" TYPE="ext4"
/ # mount -t ext4 -o ro /dev/mmcblk0p52 /mnt/r; echo rc=$?
rc=0
/ # cat /mnt/r/etc/os-release
PRETTY_NAME="Debian GNU/Linux 12 (bookworm)"
/ # cat /mnt/r/etc/a41-rootfs      # маркер на месте → поиск rootfs по маркеру сработает
/ # ls /mnt/r/etc/systemd/system/getty.target.wants/
getty@tty1.service  serial-getty@ttyGS0.service
/ # cat /mnt/r/etc/fstab
/dev/mmcblk0p52  /  ext4  rw,noatime,errors=remount-ro  0 1
/ # df -h /mnt/r
/dev/mmcblk0p52  1.9G  310.1M  1.5G  17% /mnt/r        # resize2fs при первом старте расширит до 50 ГБ
```

Что это значит:

- раздел USERDATA (`p52`, 50 ГБ) — ext4 с меткой `a41root`, читается;
- внутри полный Debian 12: `systemd`, `/etc/a41-rootfs`, `serial-getty@ttyGS0`
  и `ssh` включены, `fstab` смотрит на `p52`;
- `root` в `/etc/shadow` **залочен** (`root:*:`), пароль ставит
  `a41-firstboot.sh` при первом старте (`a41.rootpass=` или `a41`);
- **`/lib/modules` пуст** — и это правильно для текущего ядра: `find out/modules
  -name '*.ko'` даёт **0**, `modules.dep` пуст, всё нужное (включая
  `wlan_drv_gen4m`, `sec_touchscreen`, MTK display) вкомпилировано в `Image.gz`.
  Отдельных модулей нет, устанавливать нечего. Если конфиг ядра когда-нибудь
  начнёт собирать `*.ko`, они попадут в образ автоматически — см. «Сборка».

> Ошибка, которая стоила нескольких итераций: до v18 `switch_root` не
> выполнялся **ни разу** — все образы были отладочные (`a41.debug`), а эта ветка
> по замыслу останавливается на `console_shell`. Проверять rootfs надо было не
> «дождётся ли init раздела», а «есть ли раздел и монтируется ли он» — это
> делается из шелла (`blkid`, `mount -o ro`), без перепрошивки.


`a41-firstboot.service` (`ConditionPathExists=!/var/lib/a41-firstboot-done`):

1. `resize2fs <устройство, смонтированное в />` (`findmnt -no SOURCE /`) — растягивает
   образ (2 ГБ) на весь раздел USERDATA; если путь не блочное устройство, шаг
   пропускается. Жёсткого `/dev/mmcblk0p52` в скрипте больше нет: при другой
   разметке `resize2fs` мог бы попасть не в тот раздел;
2. `chpasswd` — пароль root (из `a41.rootpass=` или `a41`), только если он ещё заблокирован;
3. `ssh-keygen -A` — host-ключи (юнит стоит `Before=ssh.service`, иначе sshd упадёт);
4. `touch /var/lib/a41-firstboot-done`.

## Первая настоящая загрузка (v18, `switch_root` выполнен)

Прошит `out/boot.img` (обычный профиль, без `a41.debug`), телефон загрузился в
Debian. Живые проверки с самого телефона (логин `root` / `a41` через
`scripts/acm-console.py`):

```
root@a41:~# ls /var/lib/a41-firstboot-done
/var/lib/a41-firstboot-done              # firstboot отработал
root@a41:~# df -h /
/dev/mmcblk0p52   50G  332M   47G   1% /  # resize2fs растянул 2 ГБ образ на весь раздел
root@a41:~# head -c 14 /etc/shadow
root:$y$...                              # пароль root установлен (yescrypt)
root@a41:~# ip -4 a show rndis0
31: rndis0: <BROADCAST,MULTICAST,UP,LOWER_UP> state UP …
    inet 172.16.42.2/24 scope global rndis0
root@a41:~# systemctl is-active systemd-networkd ssh
active
active
```

Маркеры initramfs в `dmesg` (проверка, что это именно наш init довёл до
`switch_root`, а не «что-то загрузилось»):

```
[    2.214358] [a41-init] dev nodes: kmsg=yes console=yes fb0=yes root=devtmpfs
[    2.214597] [a41-init] PROBE0 emerg: userspace has kmsg
[    2.315213] [a41-init] S1 up=2.31s: USB gadget: starting (configfs + UDC bind next)
[    2.380107] [a41-init] gadget: acm.gs0 + rndis linked into c.1
[   14.360974] IPv6: ADDRCONF(NETDEV_CHANGE): rndis0: link becomes ready
[    2.403615] [a41-init] looking for rootfs on /dev/mmcblk0p52
[    2.409787] [a41-init] rootfs mounted: /dev/mmcblk0p52 -> /newroot
```

Порядок в логе «съезжает», потому что часть строк печатается до появления
`ttyGS0` и дочитывается хостом позже — ориентироваться на содержимое, не на
метки времени.

Что изменилось дальше (актуально на 2026-12-14):

- модулей по-прежнему нет — все нужные драйверы вкомпилированы в `Image.gz`;
  панель/тач работают, Wi-Fi поднят через WMT/CONSYS (`docs/06-wifi.md`),
  USB-хост/Ethernet — `docs/08-usb-host-net.md`;
- `loglevel=3` в рабочем cmdline убрал вендорский спам с консоли; интерактивно
  работать удобнее по SSH через USB-RNDIS (serial-консоль держать открытой —
  `scripts/acm-console.py`);
- MAC у `rndis0` случайный (`f_rndis`), поэтому host-интерфейс после каждого
  переподключения называется по-новому (`enx<MAC1>` → `enx<MAC2>`).

### Как зайти на телефон по USB-сети с хоста

```bash
# имя интерфейса меняется при каждом переподключении — смотрим заново:
ip -br link | grep -i enx

IF=enx<MAC>                         # ← подставить текущий
sudo ip addr replace 172.16.42.1/24 dev $IF
sudo ip link set $IF up
ping -c3 172.16.42.2
ssh root@172.16.42.2                # пароль a41 (ставит a41-firstboot.sh)
```

`172.16.42.1` нигде не настраивается автоматически: адрес на хосте ставит
человек (или `configs/`-скрипт), телефонная сторона — `25-usb0.network`
(`Address=172.16.42.2/24`) → `systemd-networkd`.

Если на хосте NetworkManager, удобнее один раз завести профиль с шаблоном:
он сам подхватит любой новый `enx…` после перезагрузки телефона.

```bash
nmcli con add type ethernet con-name a41rndis-any ifname 'enx*' \
      ipv4.method manual ipv4.addresses 172.16.42.1/24 \
      ipv6.method ignore autoconnect yes
nmcli con up a41rndis-any          # активируется автоматически при появлении enx*
```

## Сборка

```bash
./rootfs/build.sh          # debootstrap в Docker (binfmt/qemu-user) -> out/rootfs.img
```

Скрипт пишет две стадии в `rootfs/_stage1.sh` (хост-контейнер) и `rootfs/_stage2.sh`
(внутри chroot) — так не приходится экранировать кавычки в `docker run … -lc`.
В конце печатается проверка: включены ли `ssh`, `a41-firstboot`, `serial-getty@ttyGS0`,
а также volatile-журнал, маски фоновых таймеров, `fstab` с `lazytime,commit=60`
и tmpfs, `driftfile` chrony (см. `docs/11-storage.md`).

Параметры: `MIRROR=` (зеркало Debian), `IMG_SIZE=` (по умолчанию `2G`).

### Всё, что ставим, — сразу в образ (v19)

Правило проекта: правки не живут только на телефоне. Поэтому `build.sh` после
копирования оверлея делает шаг «модули ядра в образ»:

```bash
nmod=$(find /work/out/modules/lib/modules -name '*.ko' | wc -l)
if [ "$nmod" -gt 0 ]; then cp -a out/modules/lib/modules/. "$R/lib/modules/"; …
else echo "  модулей нет (всё вкомпилировано в Image.gz) — шаг пропущен"
```

Сейчас печатается «пропущен» (модулей 0), но при смене конфига ядра модули
окажутся в образе без ручных действий. `modules.dep` и прочие метаданные уже
посчитаны `modules_install` при сборке ядра, `depmod` в chroot не нужен;
симлинки `build`/`source` на дерево исходников хоста удаляются.

Пример из практики, зачем это нужно: сетевой юнит
`rootfs/overlay/etc/systemd/network/25-usb0.network` в v18 всё ещё содержал
`Name=usb0`, хотя на телефоне netdev называется `rndis0`. Живая система была
исправлена руками, но **образ оставался с багом** — то есть следующая прошивка
вернула бы «сеть не поднимается». В v19 исправлен именно оверлей (источник), и
пересобранный `out/rootfs.img` несёт правильную настройку из коробки.

## Проверка образа без телефона

```bash
e2fsck -fn out/rootfs.img                                 # целостность
debugfs -R 'ls -l /etc/systemd/system/getty.target.wants' out/rootfs.img
debugfs -R 'cat /etc/fstab' out/rootfs.img
debugfs -R 'cat /etc/pam.d/login' out/rootfs.img           # нет pam_securetty
debugfs -R 'cat /etc/systemd/network/25-usb0.network' out/rootfs.img   # Name=rndis0 usb*
debugfs -R 'ls -l /lib/modules' out/rootfs.img             # пусто: модулей в сборке нет
```

Пересборка v19 (`bf8607a1fcbc4758afabdf091b844aa1`) проверена именно так: в образе
`Name=rndis0 usb*`, `/lib/modules` пуст, `fsck OK`; прошивка подтвердила, что
`rndis0` поднимается сам, без ручных `ip` команд.

## Ограничения текущего этапа

- Wi-Fi firmware (CONSYS-бинарники `WIFI_RAM_CODE_*`, ROM/MCU-патчи,
  `WMT_SOC.cfg`) не входят в git-репозиторий: их нужно извлечь из собственной
  стоковой прошивки (`scripts/extract-stock-firmware.sh` → `out/stock-firmware/`)
  до `rootfs/build.sh`. Публичный образ собирается с ними (`/lib/firmware`),
  Wi-Fi bring-up идёт из коробки. При `WITH_FIRMWARE=0` образ собирается без
  firmware, тогда `wlan0` не появится.
- Профиль Wi-Fi-сети (SSID/PSK) в образ не входит и настраивается после
  прошивки: `a41-wifi-setup.sh "<SSID>" "<пароль>"` (см. `docs/06-wifi.md`).
- `/etc/resolv.conf` статический (`1.1.1.1`, `8.8.8.8`), DHCP-DNS не применяется.
- Swap отсутствует, `zram` не используется: 4 ГБ RAM хватает, а подкачка на
  eMMC расходовала бы ресурс флеша. Записи на eMMC сокращены настройками из
  `docs/11-storage.md` (volatile-журнал, tmpfs для `/tmp` и `/var/tmp`,
  `lazytime,commit=60`, замаскированные `apt-daily`/`dpkg-db-backup`/`e2scrub`).
- `rootfs.img` на 2 ГБ: полноценный `apt upgrade` до первого `resize2fs` может не влезть,
  поэтому расширение раздела — первое, что делает система при старте.
- `docker.io` в публичный `rootfs.img` не входит (образ минимальный); на
  рабочем телефоне Docker установлен вручную и проверен. Для запуска на этом
  ядре нужен `systemd.unified_cgroup_hierarchy=0` в cmdline `boot.img`
  (cgroup v1), установка и проверка — `docs/10-docker.md`.
- `systemctl reload systemd-networkd` в образе не работает (нет системного
  D-Bus) — для перечитывания конфига используйте `systemctl restart systemd-networkd`.
