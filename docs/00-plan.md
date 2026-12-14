# План L2: Debian на Galaxy A41 как домашний сервер

Уровень **L2**: Android не загружается; `boot.img` = наше ядро (4.14.186) + наш initramfs,
rootfs = Debian на `userdata` (`mmcblk0p52`, 50 ГБ) или microSD (`mmcblk1`).

## Фазы и статус

| # | Фаза | Риск для телефона | Статус |
|---|------|-------------------|--------|
| 0 | Страховка: стоковая прошивка, дамп разделов, OEM unlock | средний (стирание, Knox) | ✅ Гейт 0 пройден, загрузчик разблокирован, Debian загружается |
| 1 | Сборка ядра 4.14.186 под a41 | нет | ✅ `out/Image.gz` + `out/boot.img`; на устройстве проверено ядро `4.14.186 #55` |
| 2 | initramfs: busybox, USB-консоль (ACM), USB-сеть (RNDIS/ECM), switch_root | нет | ✅ `out/initramfs.cpio.gz`, `switch_root` в Debian выполнен |
| 3 | Rootfs Debian 12 arm64 + тест в qemu | нет | ✅ `out/rootfs.img` (Debian 12 bookworm arm64), на устройстве корень растянут на ~50 ГБ |
| 4 | Прошивка: Heimdall → boot + userdata, первый запуск | низкий | ✅ прошито, systemd/ssh/rndis0 работают; экранный лог и тач проверены |
| 5 | Сеть: USB → Wi-Fi (CONSYS) / USB-Ethernet; Docker | низкий | ✅ Wi-Fi, USB-хост/Ethernet и Docker работают (cgroup v1 через cmdline, `docs/10-docker.md`) |
| 6 | Харденинг 24/7: питание, зарядка, NTP, логи, доступ | — | 🟡 кнопка Power ✅; 24/7 зарядка/питание не финализированы |

## Гейт 0 (без него не прошиваем)

- [x] OEM unlocking в «Для разработчиков» включён
- [x] Скачана стоковая прошивка **A415FXXS8DXE2** (локально; в репозиторий не входит)
- [x] Дампы `boot/dtbo/vbmeta/seccfg` не потребовались: сборка совпала с устройством
- [x] Загрузчик разблокирован (Download Mode: Vol Up + Vol Down → кабель → Vol Up)
- [x] Понимание: Knox сгорает навсегда, данные стираются

## Фаза 1 — цели и критерии

Цель: `out/Image.gz` + модули + валидный `boot.img`.

Критерии готовности:
- [ ] конфиг собран из `a41-stock.config` + фрагмент (декремент: `configs/a41-target.config`)
- [ ] `make -j$(nproc) Image.gz modules` без ошибок
- [ ] `boot.img` пакуется и распаковывается (`unpack_bootimg`)
- [ ] в конфиге есть: DEVTMPFS(+MOUNT), VT/FRAMEBUFFER_CONSOLE(опц.), CIFS/NFS/SQUASHFS,
      USER_NS, IPC_NS, CGROUP_DEVICE, BLK_CGROUP, NF_TABLES, MACVLAN/VXLAN, USB_CONFIGFS_ECM
- [ ] отсутствуют: COMPAT_VDSO, IKHEADERS (ломают сборку, см. A31 docs/kernel.md)

## Фаза 2 — initramfs

- `console=ttyGS0` (USB ACM) — консоль без участия экрана
- gadget RNDIS/ECM → `rndis0 172.16.42.2/24` (имя на этом ядре) → SSH по USB
- монтирование rootfs (`root=PARTUUID=...` или `/dev/mmcblk0p52`) → `switch_root`
- проверка в `qemu-system-aarch64 -machine virt`

## Фаза 3 — rootfs

- Debian 12 bookworm arm64 (systemd 252, cgroup v1 hybrid — 4.14 подходит)
- debootstrap в Docker с binfmt; `sshd`, `chrony`, `systemd-networkd`, `supervisord`
- тестовый запуск в qemu, затем образ в `out/rootfs.img`

## Фаза 4 — прошивка

```
Download Mode: выключить → Vol Up + Vol Down → кабель → Vol Up
./scripts/flash-a41.sh        # == heimdall flash --boot ... --userdata ... (имена с PIT!)
```
Никогда не писать в `mmcblk0p3` / `mmcblk0p4`.

## Фаза 5 — сеть и Docker

- Wi-Fi: MTK connsys — драйверы `wmt_drv`/`wlan_drv_gen4m` вкомпилированы,
  userspace-лаунчер реализован на Perl (`rootfs/overlay/usr/local/bin/a41-wmt-launcher.pl`),
  бинарные firmware берутся из стоковой прошивки и входят в публичный `rootfs.img`;
  см. `docs/06-wifi.md`
- USB-хост/Ethernet: Type-C auto role-switch, RTL8153/`r8152`, DHCP `20-lan.network`;
  см. `docs/08-usb-host-net.md`
- Docker: ✅ `docker.io` 20.10.24 (arm64), `containerd` 1.6.20, `runc` 1.1.5.
  На 4.14 в cgroup v2 нет devices без eBPF (`bpf_prog_query` появился в 4.15),
  поэтому в cmdline `boot.img` добавлен `systemd.unified_cgroup_hierarchy=0` —
  systemd поднимает hybrid cgroup v1, и runc использует `devices.allow/deny`.
  Проверены `hello-world`, `alpine` с bridge-сетью/интернетом, лимиты и
  device-cgroup; подробности — `docs/10-docker.md`. В публичный `rootfs.img`
  пакет `docker.io` не входит и ставится на телефон после прошивки.

## Фаза 6 — питание и кнопки

- ✅ Кнопка Power: штатная цепочка PMIC MT6358 → `pmic_irq` → `kpd` → evdev `116`
  → демон `a41-powerkey.pl` → `systemctl poweroff` (без правок ядра).
  Разбор и проверка — `docs/07-power.md`, инструмент — `scripts/evtest-lite.pl`.
- ✅ Зарядка через USB-хаб: работает при подключении зарядки в PD-порт хаба
  (не DP): `power_role=sink`, `data_role=host`, `PRSWAP_SRCTOSNK`, Ethernet
  продолжает работать; правок ядра не потребовалось (`docs/08-usb-host-net.md`).
- ⬜ Поведение по зарядке/питанию 24/7 (`pm_power_off`, PWRHOLD, ограничение тока)

## Риски и откат

| Риск | Митигация |
|------|-----------|
| Кирпич после прошивки | Odin + стоковая A415FXXS8DXE2; дамп mtkclient |
| Потеря IMEI | не трогать efs/sec_efs (p3/p4) |
| Knox | необратимо, принять заранее |
| Wi-Fi не заводится | жить на USB-сети (RNDIS/ECM) или USB-Ethernet донгле |
| systemd капризничает на 4.14 | Devuan/Alpine как fallback |
