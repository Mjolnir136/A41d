# 11 — Ресурс eMMC: меньше записи на флеш

> Актуально на 2026-12-15: настройки в оверлее и `rootfs/build.sh`, образ
> пересобран, проверены на устройстве (см. «Проверка на устройстве»).

Внутренняя eMMC телефона — расходник: у неё ограничен ресурс циклов
программирования/стирания, а распаяна она на плате и заменить её нельзя.
Задача — убрать лишние записи, не ломая штатную работу Debian.

## Что было не так (замеры на устройстве)

- Корень `/dev/mmcblk0p52` смонтирован `rw,noatime,errors=remount-ro,data=ordered`
  (без `lazytime`, журнал ext4 коммитился каждые 5 с — по умолчанию).
- **`/tmp` и `/var/tmp` лежали на eMMC** — любой временный файл писался на флеш.
- **journald вёл постоянный журнал** `/var/log/journal`: за час отладки он вырос
  до **216 МБ** на флеше. Это главный источник записи.
- Включённые таймеры делали фоновые записи без участия пользователя:
  `apt-daily.timer` и `apt-daily-upgrade.timer` (ежедневное скачивание списков
  и автообновление пакетов), `dpkg-db-backup.timer` (ежедневный бэкап в
  `/var/backups`), `e2scrub_all.timer` (еженедельно, на plain ext4 бесполезен).
- Chrony периодически писал `driftfile` в `/var/lib/chrony/chrony.drift`.

## Что сделано

| Где | Изменение | Эффект |
|---|---|---|
| `rootfs/overlay/etc/fstab` | `/` → `rw,noatime,lazytime,commit=60,errors=remount-ro` | `lazytime` откладывает запись метаданных, `commit=60` коммитит журнал ext4 раз в 60 с вместо 5 с; `data=ordered` и барьеры сохранены |
| `rootfs/overlay/etc/fstab` | `tmpfs /tmp` (256 МБ) и `tmpfs /var/tmp` (128 МБ), `nosuid,nodev,noatime` | временные файлы и мелкие поделки не попадают на eMMC |
| `rootfs/overlay/etc/systemd/journald.conf.d/10-a41-volatile.conf` | `Storage=volatile`, `Compress=yes`, `RuntimeMaxUse=32M`, `RuntimeMaxFiles=4` | журнал живёт только в `/run` (tmpfs); текущую загрузку смотреть `journalctl -b`, после ребута логи пропадают |
| `rootfs/build.sh` (`_stage2.sh`) | `systemctl mask apt-daily.timer apt-daily-upgrade.timer dpkg-db-backup.timer e2scrub_all.timer` | никаких ежедневных фоновых записей apt/dpkg/e2scrub |
| `rootfs/build.sh` (`_stage2.sh`) | `rm -rf /var/log/journal` + чистка `/var/log/{bootstrap,dpkg,alternatives}.log`, `/var/log/apt/*` | в образе нет постоянного журнала и установочных логов |
| `rootfs/overlay/etc/chrony/chrony.conf` | `driftfile /run/chrony/chrony.drift` | driftfile в tmpfs (`RuntimeDirectory=chrony` создаёт каталог) |
| `rootfs/build.sh` (`_stage2.sh`) | проверки нового состояния в конце сборки | сборка падает, если volatile-журнал, маски или fstab не на месте |

`a41-firstboot.service` уже был одноразовым (`ConditionPathExists=!/var/lib/a41-firstboot-done`),
его не меняли.

## Что сознательно не делаем

- **Swap на диске и zram** — swap отключён (подкачка на eMMC добила бы флеш;
  zram по решению владельца не включаем; 4 ГБ RAM хватает).
- **f2fs вместо ext4** — другая ФС на том же разделе: большой риск и
  неоднозначная выгода, требует переразметки/перепрошивки.
- **ext4 без журнала (`^has_journal`) и `nobarrier`** — теряем устойчивость к
  внезапному обрыву питания; выигрыш не стоит риска.
- **Уменьшение раздела USERDATA** — на износ eMMC не влияет (wear leveling
  внутри контроллера), только теряем место.
- **`discard` в опциях монтирования** — не нужен: еженедельный `fstrim.timer`
  остаётся включённым (это правильный режим для eMMC).

## Что изменилось в эксплуатации

- **Логи не переживают перезагрузку.** `journalctl -b` показывает текущую
  загрузку, `journalctl --disk-usage` — размер в RAM (≤32 МБ). Если нужна
  история — форвардинг на удалённый syslog или на внешний USB-накопитель; для
  постоянной диагностики можно вернуть `Storage=persistent` + маленький
  `SystemMaxUse=`.
- **Обновления — вручную.** Автоматических `apt update/upgrade` больше нет:
  ```bash
  apt-get update && apt-get -y upgrade
  ```
  Делайте это осознанно и нечасто (каждое обновление — запись на eMMC).
- **Бэкап dpkg-статуса** (`/var/backups/dpkg.status.*`) больше не делается
  автоматически; при желании просто скопируйте `/var/lib/dpkg/status` на хост
  по `scp`.
- **Chrony** по-прежнему поднимается штатно; `chronyc tracking` работает,
  driftfile создаётся в `/run/chrony/`.

## Docker и eMMC

Docker в публичный образ не входит (см. `docs/10-docker.md`), но если он
установлен на устройстве — это самый активный писатель после журнала:
`overlay2`, логи контейнеров и образы лежат в `/var/lib/docker`. Рекомендации:

- по возможности вынести `data-root` на внешний USB-накопитель (или временно
  использовать tmpfs, если данные контейнера не жалко);
- ограничить логи контейнеров: `log-driver=json-file`, `max-size=10m`,
  `max-file=3` (в `/etc/docker/daemon.json`);
- не запускать без необходимости `docker pull`/пересборку образов — каждая
  операция пишет слои на флеш.

## Как измерить запись и проверить настройки

Счётчик записанных секторов eMMC (512 байт) — `/sys/block/mmcblk0/stat`,
7-й столбец (sectors written). Дельта за период простоя:

```bash
# на устройстве
s0=$(awk '{print $7}' /sys/block/mmcblk0/stat)
sleep 3600
s1=$(awk '{print $7}' /sys/block/mmcblk0/stat)
echo "$(( (s1 - s0) * 512 / 1024 )) KiB записано за час"
```

Важно: ядро 4.14 учитывает в `sectors written` и **discard** от `fstrim`
(`blk_account_io_completion()` добавляет sectors[rw] и отдельный
`discard_sectors`, которого в 11-полевом `/sys/block/mmcblk0/stat` не видно).
Поэтому после еженедельного `fstrim` счётчик может скачком вырасти на объём
свободного места (десятки ГиБ) — это не запись данных; для оценки реальной
нагрузки меряйте дельту в простое после `fstrim`.

Остаточный ресурс eMMC контроллер отдаёт в sysfs:

```bash
cat /sys/block/mmcblk0/device/life_time     # 0xNN 0xNN: 0x01=0–10 %, … 0x07=60–70 %, 0x0b=превышен
cat /sys/block/mmcblk0/device/pre_eol_info  # 0x01 normal, 0x02 warning (~80 %), 0x03 urgent (~90 %)
```

Пример диагностики конкретного устройства — `docs/12-health.md`.

Быстрая проверка конфигурации:

```bash
mount | grep -E ' on / | on /tmp | on /var/tmp '
df -h /tmp /var/tmp /run
journalctl --disk-usage
journalctl -b -n 5
ls -ld /var/log/journal 2>/dev/null || echo "нет /var/log/journal"
systemctl list-timers --all | grep -E 'apt-daily|dpkg-db-backup|e2scrub|fstrim'
systemctl is-enabled apt-daily.timer apt-daily-upgrade.timer dpkg-db-backup.timer e2scrub_all.timer
chronyc -n tracking | head -3
ls -l /run/chrony/chrony.drift
```

Ожидается: `/` с `noatime,lazytime,commit=60`; `/tmp` и `/var/tmp` — tmpfs;
`journalctl --disk-usage` — единицы/десятки МБ в `/run/log/journal`;
`/var/log/journal` отсутствует; четыре таймера `masked` (symlink на
`/dev/null`), `fstrim.timer` включён; `chrony.drift` лежит в `/run/chrony/`.

## Проверка на устройстве

Настройки применены на рабочем телефоне (файлы оверлея разложены, таймеры
замаскированы, `/var/log/journal` удалён) и проверены после перезагрузки:

```
/dev/mmcblk0p52 on / type ext4 (rw,noatime,lazytime,errors=remount-ro,commit=60,data=ordered)
tmpfs on /tmp type tmpfs (rw,nosuid,nodev,noatime,size=262144k)
tmpfs on /var/tmp type tmpfs (rw,nosuid,nodev,noatime,size=131072k)
Archived and active journals take up 6.5M in the file system.
ls: cannot access '/var/log/journal': No such file or directory
apt-daily.timer: masked
apt-daily-upgrade.timer: masked
dpkg-db-backup.timer: masked
e2scrub_all.timer: masked
fstrim.timer: enabled
systemctl --failed: 0 loaded units listed
/proc/swaps: пусто
chrony: active, /run/chrony — каталог _chrony 0700 (driftfile появится после первой синхронизации)
a41-upsd: active
```

- **Запись на eMMC:** до изменений (постоянный журнал, контейнер Docker
  `flaresolverr` запущен) — **1366 КиБ за 60 с**; после (volatile-журнал, тот
  же контейнер запущен) — **2 КиБ за 60 с**. Журнал текущей загрузки — 6.5 МБ
  в `/run/log/journal` (RAM) вместо 216 МБ на eMMC.
- `out/rootfs.img` пересобран `WITH_FIRMWARE=1 ./rootfs/build.sh`: проверки
  сборки зелёные (`journald volatile`, `apt-daily`/`dpkg-db-backup`/`e2scrub`
  masked, `fstab`, `chrony driftfile`), `e2fsck OK`; `debugfs` подтверждает
  новые файлы в образе.
- Ядро по-прежнему печатает много отладочного спама (`a41_screenlog: alive`,
  `EMI MPU violation`, `sec_bat_get_property` и т.п.) — теперь он остаётся в
  RAM. Если понадобится снизить нагрузку на CPU/память, это отдельная задача
  (уровень printk/периодичность сообщений в ядре).
