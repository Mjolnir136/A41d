# A41 Server — Debian Linux на Samsung Galaxy A41

[Русский](#русский) | [English](#english)

> **Сделано с помощью ИИ `deepseek-v4-flash`.**

## Русский

### Что это

Проект превращает Samsung Galaxy A41 (SM-A415F, MediaTek MT6768, arm64) в
headless-сервер с нативным **Debian 12 (bookworm)**: без Android, Termux и proot.
Загружается собственное ядро Linux **4.14.186** (downstream Samsung/MTK,
`Galaxy-MT6768/android_kernel_samsung_mt6768`, ветка `lineage-19.1`), собственный
initramfs и rootfs на разделе `userdata` (~50 ГБ).

### Что входит

- **Ядро 4.14.186.** Фрагмент конфига для systemd/контейнеров: DEVTMPFS, namespaces,
  cgroups, NFS/CIFS/SQUASHFS, netfilter/bridge/veth/macvlan/vxlan, seccomp, keys,
  POSIX mqueue. Вкомпилированы USB-gadget (ACM/RNDIS/ECM/NCM), USB-хост MTK
  (HDRC/OTG, Type-C, MUIC S2MU106), USB-Ethernet (RTL8150/8152, AX8817x/88179,
  CDC Ether/EEM/NCM/MBIM, SMSC75xx/95xx), USB storage и Wi-Fi WMT/CONSYS 6768.
  Модулей `.ko` нет — всё собрано `=y`. Правки: сборка под GCC 11, собственный
  экранный лог `a41_screenlog` (ASCII-вывод printk в framebuffer), исправление
  `mt_power_off()` для настоящего выключения, фикс размера фрагмента патча
  `wmt_ic_soc.c` и др. (см. `configs/a41-fragment.config`, `docs/02-kernel.md`).
- **initramfs.** Статический busybox 1.36.1 (aarch64), configfs-гаджет
  `acm.gs0` + `rndis.usb0`, консоль `ttyGS0` и сеть `rndis0=172.16.42.2/24`,
  поиск rootfs по маркеру `/etc/a41-rootfs` и `switch_root`.
- **Debian 12 rootfs.** `openssh-server`, `chrony`, `systemd-networkd`,
  `wpa_supplicant`, `iw`, `curl` и базовые утилиты; оверлей с `20-lan.network`
  (DHCP + метрика 100 для USB-Ethernet), `25-usb0.network` (статический
  `172.16.42.2/24` для `rndis0`), `25-wlan0.network` (DHCP), первым стартом
  (`resize2fs`, пароль root, host-ключи SSH), Wi-Fi-сервисами
  (`a41-wmt-launcher.pl`, `a41-wifi-setup.sh`), кнопкой Power
  (`a41-powerkey.pl`: удержание 2 с → `poweroff`) и UPS-демоном батареи
  (`a41-upsd`: окно 50–60 % с float без trickle, лимиты тока, температурный
  стоп и `poweroff` при перегреве/низком заряде; см. `docs/07-power.md`).
- **Бережём eMMC.** Корень смонтирован с `lazytime,commit=60`, `/tmp` и
  `/var/tmp` — в tmpfs, журнал systemd только в RAM (`Storage=volatile`),
  замаскированы ежедневные `apt-daily`/`apt-daily-upgrade`/`dpkg-db-backup`/
  `e2scrub_all`, `driftfile` chrony — в `/run`; swap и zram не используются
  (см. `docs/11-storage.md`).
- **USB-хост и Ethernet.** При подключении USB-C-хаба порт автоматически уходит
  в `host/source`; проверено с Lemorele TC46 + Realtek RTL8153 (`0bda:8153`,
  `r8152`): DHCP, интернет, SSH одновременно по Ethernet и Wi-Fi (Wi-Fi —
  резервный маршрут). При зарядке через PD-порт хаба порт остаётся хостом
  (`PRSWAP_SRCTOSNK`), Ethernet продолжает работать; при отключении хаба
  телефон возвращается в `device/sink` и RNDIS-режим.
- **Скрипты и документация.** Сборка/упаковка/прошивка Heimdall, диагностика,
  USB-консоль, извлечение firmware из собственной стоковой прошивки; описание
  этапов — в `docs/` (на русском).

### Что проверено

Загрузка Debian 12, systemd, SSH по USB-RNDIS, Wi-Fi (WMT/CONSYS, RF-калибровка,
DHCP), USB-хост с Ethernet, зарядка через PD-порт USB-хаба, возврат к ПК
(RNDIS), кнопка Power, экранный лог, корень ~50 ГБ после `resize2fs`,
Docker (`hello-world`, `alpine` с bridge-сетью, лимиты и device-cgroup),
UPS-режим батареи (окно 50–60 %, float `CHARGING_OFF`, лимиты входа/fcc,
температурный стоп), настройки ресурса eMMC (volatile-журнал, tmpfs для
`/tmp` и `/var/tmp`, `lazytime,commit=60`, маски фоновых таймеров).
Длительная работа (2026-12-18, uptime 2 дня 11 ч): RAM ~3,1 ГиБ available без
swap/ошибок; eMMC `life_time=0x07 0x07` (исторический износ 60–70 %),
`pre_eol_info=0x01`, запись в простое 0 КиБ/60 с; батарея 60 % `Not charging`
(float), `health=Good`, 27.6 °C; FlareSolverr 3.5.2 и TorrentAssistant
работают — подробности в `docs/12-health.md`.


### Ограничения

- Только SM-A415F/MT6768; нужен разблокированный загрузчик (Knox сгорает
  навсегда). Разделы EFS/sec_efs (`mmcblk0p3/p4`) трогать нельзя.
- В репозитории **нет** стоковой прошивки и готовых образов (`*.img`): они
  исключены `.gitignore`. Стоковую прошивку нужно иметь локально (для DTB и
  извлечения firmware Wi-Fi); в публичный `rootfs.img` входят все бинарные
  firmware из `out/stock-firmware` (Wi-Fi/BT/touch/NFC), но не исходники и не
  результаты декомпиляции.
- Wi-Fi-профиль (SSID/PSK) в образ не входит: настраивается после прошивки
  командой `a41-wifi-setup.sh "<SSID>" "<пароль>"`. `/etc/resolv.conf`
  статический (`1.1.1.1`, `8.8.8.8`), DHCP-DNS не применяется.
- Headless-система: графического окружения нет, на экране — только текстовый
  лог ядра (ASCII). Модем/звонки/SMS/камера не реализованы.
- USB-хост проверен с Lemorele TC46 + RTL8153; другие совместимые адаптеры
  должны работать через встроенные драйверы, но не тестировались. Проверено
  горячее подключение; перезагрузка с уже подключённым хабом отдельно не
  проверялась. USB-линк — 2.0 (480 Мбит/с), скорость SSH ограничена CPU.
- Docker проверен на телефоне (`docker.io` 20.10.24, `containerd` 1.6.20,
  `runc` 1.1.5) с cgroup v1 через `systemd.unified_cgroup_hierarchy=0` в
  cmdline `boot.img`; в публичный `rootfs.img` пакет `docker.io` не входит —
  установка описана в `docs/10-docker.md`. Swap и zram не используются; журнал
  systemd хранится только в RAM и не переживает перезагрузку — см.
  `docs/11-storage.md`.
- `systemctl reload systemd-networkd` не работает (нет системного D-Bus) —
  используйте `systemctl restart systemd-networkd`.
- Выключение с подключённым USB-кабелем может привести к повторному старту
  из-за VBUS/загрузчика. UPS-режим батареи (окно 50–60 %, лимиты тока,
  температурный стоп) реализован в ядре (`CONFIG_STORE_MODE=y`, `A41_UPS_*`
  в `sec_battery`) и демоне `a41-upsd`; параметры и проверка — в
  `docs/07-power.md`.
- Пароль root по умолчанию — `a41`; обязательно смените его (`passwd`) и
  отключите `PasswordAuthentication` после настройки SSH-ключей.

### Сборка

Нужны Linux-хост с Docker, `git`, `python3`, `lz4`, `heimdall-flash` и
разблокированный телефон. Стоковая прошивка Samsung и итоговые образы **не
коммитятся** и в репозитории отсутствуют.

```bash
# 1. Образ сборщика (Ubuntu 22.04 + aarch64 GCC + dtc)
./scripts/build-image.sh

# 2. Исходники ядра (не входят в репозиторий)
git clone https://github.com/Galaxy-MT6768/android_kernel_samsung_mt6768.git kernel-src
git -C kernel-src checkout 48d7bfb222e1e722b9c77f78beef056d0011f4cc

# 3. Стоковая прошивка — только локально (путь на ваш выбор)
mkdir -p stock && cp /path/to/AP_*.tar.md5 stock/
./scripts/check-gate0.sh          # проверит AP и извлечёт out/backup/stock-boot.dtb

# 4. Ядро
./scripts/apply-a31-fixes.sh
./scripts/apply-a41-ups-kernel.sh
./scripts/kernel-config.sh
./scripts/kernel-build.sh

# 5. Firmware Wi-Fi из своей стоковой прошивки (входит в публичный образ)
./scripts/extract-stock-firmware.sh

# 6. initramfs, rootfs и boot.img
./initramfs/build.sh
./rootfs/build.sh
./scripts/pack-bootimg.sh

# 7. Прошивка (Download Mode, загрузчик разблокирован)
heimdall print-pit --no-reboot > out/logs/pit.txt
./scripts/flash-a41.sh

# 8. Готовый релиз для других пользователей -> dist/
#    (Odin AP .tar.md5 + Linux/Heimdall архив с образами и инструкцией).
#    Публичный образ по умолчанию включает firmware; WITH_FIRMWARE=0 — без firmware.
./scripts/make-release.sh
```

Подробности, диагностика и ручной откат — `docs/05-flash.md`. Не трогайте
`mmcblk0p3/p4` (EFS/sec_efs). Упаковка релиза и санитизация образа —
`docs/09-release.md`.

### Вход и подключение по USB

- **Логин root:** `root` / **`a41`** (или значение параметра ядра
  `a41.rootpass=...`); пароль ставит `a41-firstboot.sh` при первом старте.
  Сразу смените: `passwd`.
- **USB-консоль (CDC ACM):** `/dev/ttyACM*` на хосте ↔ `ttyGS0` на телефоне,
  115200. Порт нельзя закрывать после открытия (getty умирает по SIGHUP):
  ```bash
  ./scripts/acm-console.py &            # держит порт и пишет out/logs/acm-console.log
  printf 'id\r' > /tmp/a41-acm-in       # отправить команду
  tail -f out/logs/acm-console.log
  ```
  Для доступа без `sudo` установите `configs/99-a41-usb.rules`.
- **SSH по USB (RNDIS):** телефон `172.16.42.2/24`. На хосте:
  ```bash
  sudo ./scripts/usb-net.sh             # назначает 172.16.42.1/24 USB-интерфейсу
  ssh root@172.16.42.2
  ```
  Имя интерфейса на хосте может меняться после переподключения (`enx...`/`usb...`).
- **USB-хост/Ethernet:** подключите USB-C-хаб с сетевым адаптером — телефон сам
  станет `host/source`; `20-lan.network` поднимет DHCP на `eth*`/`enx*`/`usb*`,
  Wi-Fi останется запасным маршрутом. Отключите хаб — вернётся RNDIS-режим.

### Документация

`docs/00-plan.md`, `docs/01-gate0.md`, `docs/02-kernel.md`, `docs/03-initramfs.md`,
`docs/04-rootfs.md`, `docs/05-flash.md`, `docs/06-wifi.md`, `docs/07-power.md`,
`docs/08-usb-host-net.md`, `docs/09-release.md`, `docs/10-docker.md`,
`docs/11-storage.md`, `docs/12-health.md`
(на русском).

## English

### What is this?

This project turns a Samsung Galaxy A41 (SM-A415F, MediaTek MT6768, arm64) into a
headless server running native **Debian 12 (bookworm)** — no Android, Termux or
proot. It boots a custom Linux **4.14.186** kernel (Samsung/MTK downstream,
`Galaxy-MT6768/android_kernel_samsung_mt6768`, branch `lineage-19.1`), a custom
initramfs, and a rootfs on the `userdata` partition (~50 GB).

**Built with the help of AI `deepseek-v4-flash`.**

### What is included

- **Linux 4.14.186 kernel.** Config fragment for systemd/containers: DEVTMPFS,
  namespaces, cgroups, NFS/CIFS/SQUASHFS, netfilter/bridge/veth/macvlan/vxlan,
  seccomp, keys, POSIX mqueue. Built-in USB gadget (ACM/RNDIS/ECM/NCM), MTK USB
  host (HDRC/OTG, Type-C, MUIC S2MU106), USB-Ethernet (RTL8150/8152,
  AX8817x/88179, CDC Ether/EEM/NCM/MBIM, SMSC75xx/95xx), USB storage, and
  WMT/CONSYS 6768 Wi-Fi. There are no `.ko` modules — everything is built `=y`.
  Patches: GCC 11 build fixes, custom `a41_screenlog` framebuffer console driver
  (ASCII printk output on screen), `mt_power_off()` fix for real shutdown,
  `wmt_ic_soc.c` patch-fragment size fix, etc. (see `configs/a41-fragment.config`,
  `docs/02-kernel.md`).
- **initramfs.** Static busybox 1.36.1 (aarch64), configfs gadget `acm.gs0` +
  `rndis.usb0`, `ttyGS0` console and `rndis0=172.16.42.2/24` network, rootfs
  discovery by the `/etc/a41-rootfs` marker, and `switch_root`.
- **Debian 12 rootfs.** `openssh-server`, `chrony`, `systemd-networkd`,
  `wpa_supplicant`, `iw`, `curl` and base tools; overlay with `20-lan.network`
  (DHCP + metric 100 for USB-Ethernet), `25-usb0.network` (static `172.16.42.2/24`
  for `rndis0`), `25-wlan0.network` (DHCP), first-boot setup (`resize2fs`, root
  password, SSH host keys), Wi-Fi services (`a41-wmt-launcher.pl`,
  `a41-wifi-setup.sh`), a Power-button daemon (`a41-powerkey.pl`: hold 2 s →
  `poweroff`), and a battery UPS daemon (`a41-upsd`: 50–60 % float window,
  current limits, temperature cutoff, and `poweroff` on overheat/low battery;
  see `docs/07-power.md`).
- **eMMC longevity.** Root is mounted with `lazytime,commit=60`, `/tmp` and
  `/var/tmp` are tmpfs, the systemd journal is RAM-only (`Storage=volatile`),
  the daily `apt-daily`/`apt-daily-upgrade`/`dpkg-db-backup`/`e2scrub_all`
  timers are masked, and chrony's `driftfile` lives in `/run`; swap and zram
  are not used (see `docs/11-storage.md`).
- **USB host and Ethernet.** When a USB-C hub is attached, the port automatically
  switches to `host/source`; verified with a Lemorele TC46 hub + Realtek RTL8153
  (`0bda:8153`, `r8152`): DHCP, internet, and SSH over both Ethernet and Wi-Fi
  simultaneously (Wi-Fi is the fallback route). Charging works when the charger
  is plugged into the hub's **PD** port (`PRSWAP_SRCTOSNK`): the port stays in
  host mode and Ethernet keeps working. Removing the hub returns the phone to
  `device/sink` RNDIS mode.
- **Scripts and documentation.** Build/pack/flash via Heimdall, diagnostics, USB
  console, firmware extraction from your own stock firmware; phase-by-phase
  documentation is in `docs/` (Russian).

### Verified

Debian 12 boot, systemd, SSH over USB RNDIS, Wi-Fi (WMT/CONSYS, RF calibration,
DHCP), USB host with Ethernet, charging via the hub's PD port, return to PC
(RNDIS), Power button, screen log, ~50 GB root filesystem after `resize2fs`,
and Docker (`hello-world`, `alpine` with bridge networking, limits and
device-cgroup), battery UPS mode (50–60 % window, `CHARGING_OFF` float,
input/fcc limits, temperature cutoff), and eMMC longevity settings (volatile
journal, tmpfs `/tmp` and `/var/tmp`, `lazytime,commit=60`, masked background
timers). Long-run check (2026-12-18, uptime 2 d 11 h): RAM ~3.1 GiB available
with no swap/errors; eMMC `life_time=0x07 0x07` (historical 60–70 % wear),
`pre_eol_info=0x01`, idle writes 0 KiB/60 s; battery 60 % `Not charging`
(float), `health=Good`, 27.6 °C; FlareSolverr 3.5.2 and TorrentAssistant
running — see `docs/12-health.md`.


### Limitations

- SM-A415F/MT6768 only; an unlocked bootloader is required (Knox is tripped
  permanently). Never touch the EFS/sec_efs partitions (`mmcblk0p3/p4`).
- The repository contains **no** stock firmware and no built images (`*.img`);
  they are excluded by `.gitignore`. Keep your own stock firmware locally (needed
  for the DTB and to extract Wi-Fi firmware); the public `rootfs.img` includes all
  binary firmware from `out/stock-firmware` (Wi-Fi/BT/touch/NFC), but no source
  or decompiled code.
- The Wi-Fi profile (SSID/PSK) is not baked into the image: configure it after
  flashing with `a41-wifi-setup.sh "<SSID>" "<password>"`. `/etc/resolv.conf` is
  static (`1.1.1.1`, `8.8.8.8`); DHCP DNS is not applied.
- Headless system: no graphical desktop, the screen only shows a text kernel log
  (ASCII). Modem/calls/SMS/camera are not implemented.
- USB host was verified with a Lemorele TC46 + RTL8153; other compatible adapters
  should work through the built-in drivers, but are untested. Hot-plug was
  verified; rebooting with the hub already attached was not separately tested.
  The USB link is 2.0 (480 Mbps); SSH throughput is CPU-bound.
- Docker is tested on the phone (`docker.io` 20.10.24, `containerd` 1.6.20,
  `runc` 1.1.5) with cgroup v1 via `systemd.unified_cgroup_hierarchy=0` in the
  `boot.img` cmdline; `docker.io` is not included in the public `rootfs.img` —
  see `docs/10-docker.md` for installation. No swap or zram; the systemd journal
  is volatile (RAM only, lost on reboot) — see `docs/11-storage.md`.
- `systemctl reload systemd-networkd` does not work (no system D-Bus); use
  `systemctl restart systemd-networkd`.
- Powering off with a USB cable attached may reboot because of VBUS/bootloader
  behavior. Battery UPS mode (50–60 % window, current limits, temperature
  cutoff) is implemented in the kernel (`CONFIG_STORE_MODE=y`, `A41_UPS_*` in
  `sec_battery`) and the `a41-upsd` daemon; see `docs/07-power.md`.
- The default root password is `a41`; change it immediately (`passwd`) and
  disable `PasswordAuthentication` after setting up SSH keys.

### Building

Requires a Linux host with Docker, `git`, `python3`, `lz4`, `heimdall-flash`, and
an unlocked phone. Samsung stock firmware and final images are **never committed**
and are not present in this repository.

```bash
# 1. Builder image (Ubuntu 22.04 + aarch64 GCC + dtc)
./scripts/build-image.sh

# 2. Kernel sources (not included in this repository)
git clone https://github.com/Galaxy-MT6768/android_kernel_samsung_mt6768.git kernel-src
git -C kernel-src checkout 48d7bfb222e1e722b9c77f78beef056d0011f4cc

# 3. Stock firmware — keep it local only
mkdir -p stock && cp /path/to/AP_*.tar.md5 stock/
./scripts/check-gate0.sh          # validates AP and extracts out/backup/stock-boot.dtb

# 4. Kernel
./scripts/apply-a31-fixes.sh
./scripts/apply-a41-ups-kernel.sh
./scripts/kernel-config.sh
./scripts/kernel-build.sh

# 5. Wi-Fi firmware from your own stock firmware (included in the public image)
./scripts/extract-stock-firmware.sh

# 6. initramfs, rootfs and boot.img
./initramfs/build.sh
./rootfs/build.sh
./scripts/pack-bootimg.sh

# 7. Flash (Download Mode, unlocked bootloader)
heimdall print-pit --no-reboot > out/logs/pit.txt
./scripts/flash-a41.sh

# 8. Public release for other users -> dist/
#    (Odin AP .tar.md5 + Linux/Heimdall bundle with images and instructions).
#    Public image includes firmware by default; WITH_FIRMWARE=0 builds without it.
./scripts/make-release.sh
```

See `docs/05-flash.md` for details, diagnostics, and rollback. Never touch
`mmcblk0p3/p4` (EFS/sec_efs). Release packaging and image sanitization are
described in `docs/09-release.md` (Russian).

### Login and USB connection

- **Root login:** `root` / **`a41`** (or the kernel cmdline value
  `a41.rootpass=...`); `a41-firstboot.sh` sets it on first boot. Change it
  immediately: `passwd`.
- **USB console (CDC ACM):** host `/dev/ttyACM*` ↔ phone `ttyGS0`, 115200. Do not
  open/close the port repeatedly (getty dies on SIGHUP):
  ```bash
  ./scripts/acm-console.py &            # keeps the port open, logs to out/logs/acm-console.log
  printf 'id\r' > /tmp/a41-acm-in       # send a command
  tail -f out/logs/acm-console.log
  ```
  Install `configs/99-a41-usb.rules` for access without `sudo`.
- **SSH over USB (RNDIS):** phone is `172.16.42.2/24`. On the host:
  ```bash
  sudo ./scripts/usb-net.sh             # assigns 172.16.42.1/24 to the USB interface
  ssh root@172.16.42.2
  ```
  The host interface name may change after reconnecting (`enx...`/`usb...`).
- **USB host/Ethernet:** attach a USB-C hub with a network adapter — the phone
  automatically becomes `host/source`; `20-lan.network` brings up DHCP on
  `eth*`/`enx*`/`usb*`, with Wi-Fi as the fallback route. Unplug the hub to
  return to RNDIS mode.

### Documentation

`docs/00-plan.md`, `docs/01-gate0.md`, `docs/02-kernel.md`, `docs/03-initramfs.md`,
`docs/04-rootfs.md`, `docs/05-flash.md`, `docs/06-wifi.md`, `docs/07-power.md`,
`docs/08-usb-host-net.md`, `docs/09-release.md`, `docs/10-docker.md`,
`docs/11-storage.md`, `docs/12-health.md` (in Russian).
