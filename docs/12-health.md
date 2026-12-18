# 12 — Диагностика после длительной работы (2026-12-18)

> Снимок рабочего Samsung Galaxy A41 (SM-A415F, MT6768), ядро **4.14.186**,
> Debian 12. Телефон проработал без перезагрузки **2 дня 11 часов** (uptime
> 212 291 с, старт 2026-12-15 ~22:15 MSK). Проверялись RAM, ресурс eMMC,
> батарея и UPS-режим, температуры, сервисы, сеть, Docker/FlareSolverr,
> TorrentAssistant и синхронизация времени. Все команды выполнялись на
> устройстве под root; история журнала ограничена RAM (`Storage=volatile`),
> поэтому часть выводов — по текущему снимку и живому sysfs.

## Итог

| Узел | Состояние на 2026-12-18 | Вывод |
|---|---|---|
| RAM | 3666 МиБ всего, ~3,1 ГиБ available, swap/zram не используются, ошибок памяти нет | Норма |
| eMMC | `life_time=0x07 0x07` (расчётно израсходовано 60–70 % ресурса), `pre_eol_info=0x01`, ошибок нет, запись в простое **0 КиБ/60 с** | Работает, но остаточный ресурс ограничен — следить |
| Батарея | 60 %, `Not charging` (float), `health=Good`, 3.962 В, 27.6 °C, `charge_counter` 2.1315 А·ч из 3.5 А·ч | Норма, UPS-режим работает как задумано |
| UPS/питание | `a41-upsd` active, `UPS_HOLD=1`, `hot=0`, `cold=0`, `disable=0`, событий `poweroff` нет | Норма |
| Сервисы | `a41-upsd`, `a41-powerkey`, `a41-screen*`, `a41-wmt-launcher`, `docker`, `systemd-logind`, `chrony`, `systemd-networkd`, `ssh` — active | Норма; `a41-wifi` inactive (Wi-Fi не подключён) |
| Сеть | Ethernet `enxfc1928617480` UP `192.168.1.11/24`, default via `192.168.1.1`; `wlan0` DOWN, `rndis0` DOWN | Норма для работы через USB-Ethernet |
| Docker | FlareSolverr 3.5.2, `127.0.0.1:8191`, HTTP 200, контейнер up 2 days; TorrentAssistant.Bot запущен | Норма |
| Время | chrony синхронизирован (offset ~0.00017 с), RTC `2026-12-18 09:33 MSK` | Норма |
| Load average | ~21 при 97–98 % idle CPU — это 20 kernel-потоков в `D`-состоянии, а не нагрузка | Особенность MTK-ядра, не ошибка |

Единственный failed unit — `systemd-networkd-wait-online.service` (ожидание сети
на раннем старте, когда ещё нет `rndis0`/`wlan0`/Ethernet); на работу не влияет.

## Система и load average

```
$ uptime
 09:13:41 up 2 days, 10:58,  0 user,  load average: 21.43, 21.26, 21.27
$ cat /proc/loadavg
21.43 21.26 21.27 1/415 56709
$ nproc
8
$ vmstat 1 5
 r  b   swpd   free   buff  cache   si   so    bi    bo   in   cs us sy id wa st
 1  0      0 1524820  51812 1775912    0    0     0     2   52   41  0  2 98  0  0
 2  0      0 1524820  51812 1775912    0    0     0     0  540  411  0  3 97  0  0
```

`load average` ~21 объясняется ровно **20 потоками ядра в состоянии `D`**:
`wdtk-0..7` (8), `tee_irq_bh`, `tee_scheduler`, `ccci_poll1`, `ddp_irq_log_kth`,
`disp_idlemgr`, `disp_check`, `decouple_trigger`, `gauge_timer_thr`,
`mmc-cmdqd/0`, `rpmb_open`, `ipi_cpu_dvfs_rt`, `qos_recv`. Это штатные потоки
MTK-ядра, которые спят в `D` (`msleep`/ожидание прерывания), а Linux учитывает
`D`-состояние в load average. CPU при этом почти полностью свободен (97–98 %
idle, `wa=0`), очередей и CPU-нагрузки нет. Например, `rpmb_open` стоит в
`msleep` внутри `mcp_open_session` (TEE RPMB) и за всё время работы потратил
~9 минут CPU. Лечить не нужно; это не сбой и не утечка.

## Память (RAM)

```
MemTotal:        3753756 kB   (3666 МиБ, ~3.58 ГиБ)
MemFree:         1546752 kB
MemAvailable:    3244892 kB   (~3.1 ГиБ)
Buffers:           47520 kB
Cached:          1648300 kB
Slab:             162720 kB   (SReclaimable 112420, SUnreclaim 50300)
Committed_AS:    1060792 kB
SwapTotal:             0 kB   (/proc/swaps пуст)
```

- `zram0` в системе есть, но не используется (`/sys/block/zram0` = 0 Б, swap
  отсутствует) — как и запланировано в `docs/11-storage.md`.
- Признаков нехватки памяти нет: OOM-killer не срабатывал, `page allocation
  failure`, `Bad page`, `Out of memory` в `dmesg` отсутствуют
  (`dmesg_err_count=0` по выборке ошибок памяти/диска/MMC).
- Оперативная память не имеет износа в смысле циклов записи (это не флеш);
  ECC/счётчиков коррекции ошибок на платформе нет. По доступным признакам RAM
  здорова: 3,1 ГиБ available при работающих Docker/FlareSolverr (778 МБ образ)
  и TorrentAssistant.Bot.
- В `dmesg` остаётся известный отладочный спам MTK: `fps_et7xx_work_func_debug`
  раз в ~11 с, `s2mu106-fuelgauge`/`s2mu106_test_read` раз в ~30 с и т.п. Он
  занимает RAM-журнал, но не является ошибками памяти; уменьшение printk —
  отдельная задача (упоминалось в `docs/11-storage.md`).

## eMMC: остаточный ресурс и запись

### `life_time` и `pre_eol_info`

```
$ cat /sys/block/mmcblk0/device/name /sys/block/mmcblk0/device/date
DH6DAB
06/2020
$ cat /sys/block/mmcblk0/device/life_time
0x07 0x07
$ cat /sys/block/mmcblk0/device/pre_eol_info
0x01
```

По JEDEC eMMC:

- `DEVICE_LIFE_TIME_EST_TYP_A/B` — оценка израсходованного ресурса шагами по
  10 %: `0x01` = 0–10 %, `0x02` = 10–20 %, …, `0x07` = **60–70 %**,
  `0x0A` = 90–100 %, `0x0B` = ресурс превышен. У нас `0x07 0x07` — обе оценки
  (тип A и тип B) показывают 60–70 %.
- `PRE_EOL_INFO`: `0x01` = normal (норма), `0x02` = warning (≈80 %),
  `0x03` = urgent (≈90 %). У нас `0x01`, то есть контроллер ещё не перешёл в
  предупреждение, но запас оценён примерно в **30–40 %**.

Это **исторический износ конкретного экземпляра** (eMMC Samsung `DH6DAB`
выпущена 06/2020 и до проекта годами работала под Android), а не результат
работы Debian-сервера: корень Debian смонтирован на этом разделе только с
декабря 2026. Сбросить или «пересчитать» `life_time` нельзя. Практический
вывод: сервер работает штатно, но eMMC — расходник с ограниченным остатком;
нужно избегать постоянных интенсивных записей (торренты/логи/пересборки
образов на флеше) и периодически проверять `life_time`/`pre_eol_info`. При
переходе `pre_eol_info` в `0x02`/`0x03` стоит заранее планировать перенос
данных/замену устройства или вынос нагрузки на внешний USB-накопитель.

### Счётчик записи и почему он большой

```
$ cat /sys/block/mmcblk0/stat
7089 249 281482 3688 22317 43185 107647200 186240 0 21112 190636
$ cat /sys/block/mmcblk0p52/stat
6019 249 252882 2328 18441 43185 107647200 185676 0 20568 188724
```

7-й столбец (`sectors written`) = `107 647 200` секторов ≈ **51,3 ГиБ**
(55,1 млрд байт) с момента загрузки. Это не 51 ГиБ полезной записи:

- `fstrim.timer` отработал **2026-12-15 22:32:37 MSK** (через ~15 минут после
  первого старта; `stamp-fstrim.timer` создан, следующий запуск —
  `Mon 2026-12-21 00:21:54 MSK`). `fstrim` отправил discard на свободное место
  раздела 50,2 ГиБ (~48 ГиБ), а ядро 4.14 в `blk_account_io_completion()`
  учитывает discard и в `sectors[WRITE]`, и в отдельном `discard_sectors`
  (в 11-полевом `/sys/block/mmcblk0/stat` последнего не видно).
- Остальное — разовая установка: `docker.io`, образ FlareSolverr (778 МБ,
  распаковка слоёв), TorrentAssistant (~73 МБ) и т.п.
- В простое записи нет: замер за 60 с дал `sectors_delta=0`,
  **0 КиБ/60 с**, счётчик `sectors written` не изменился (ранее в
  `docs/11-storage.md` было 2 КиБ/60 с — тоже в пределах шума).
- Ошибок нет: `/sys/fs/ext4/mmcblk0p52/errors_count=0`, в `dmesg` нет
  `I/O error`/`EXT4-fs error`/`mmc0: error`/`timeout`.

Настройки ресурса eMMC подтверждены на устройстве: `/` смонтирован
`rw,noatime,lazytime,errors=remount-ro,commit=60,data=ordered`; `/tmp` (256 МБ)
и `/var/tmp` (128 МБ) — tmpfs; `/var/log/journal` отсутствует, журнал занимает
**8,3 МиБ** в `/run` (tmpfs), `/var/log` — 112 КиБ; `apt-daily`,
`apt-daily-upgrade`, `dpkg-db-backup`, `e2scrub_all` — `masked`, `fstrim.timer`
— `enabled`; swap пуст, `zram0` не используется; корень занимает 1,8 ГиБ из
50 ГиБ (4 %).

Рекомендации по eMMC: не запускать без необходимости `docker pull`/пересборку
образов и не хранить активные торренты/базы на eMMC; по возможности вынести
`data-root` Docker и загрузки на внешний USB-накопитель (см.
`docs/11-storage.md`); `fstrim.timer` не отключать; раз в несколько недель
смотреть `life_time` и `pre_eol_info`. При желании можно освободить ~220 МиБ
кэша apt (`apt-get clean`, `/var/cache/apt` 144 МиБ + `/var/lib/apt/lists`
79 МиБ) — на износ это почти не влияет, но уменьшает занятое место.


## Батарея и UPS-режим

```
$ cat /run/a41-upsd.state
CAPACITY=60
TEMP=276
STATUS=Not charging
HEALTH=Good
CABLE=1
CURRENT_NOW=2
VOLTAGE_NOW=3962000
UPS_HOLD=1
UPS_HOT=0
UPS_COLD=0
CHARGE_DISABLE=0
ACTION=none

$ cat /sys/class/power_supply/battery/{capacity,status,health,temp,voltage_now,\
batt_current_ua_now,charge_counter,charge_full,charge_full_design,store_mode,\
batt_charge_disable}
60
Not charging
Good
276
3962000
-7000
2131500
3500000
3500000
1
0
```

- **SOC 60 %** — верхняя граница UPS-окна 50–60 % (`docs/07-power.md`);
  `STATUS=Not charging`, `store_mode=1`, `UPS_HOLD=1` — ядро и демон держат
  float: VBUS питает систему, батарея не подзаряжается. `UPS_HOT=0`,
  `UPS_COLD=0`, `CHARGE_DISABLE=0`, `ACTION=none`; в текущем журнале
  `a41-upsd` нет событий `hot=1`/`cold=1`/`disable=1`/`POWEROFF`.
  `CABLE=1`, `usb/online=1`, `ac/online=0` — питание идёт через USB-порт хаба.
- **Температура** 27.6 °C (`276` = 0.1 °C), напряжение 3.962 В; ток АКБ
  `batt_current_ua_now=-7000` мкА (−7 мА), среднее −6 мА — батарея практически
  не нагружена (небольшой разряд/саморазряд при питании от VBUS), зарядного
  тока нет. В выборке журнала за текущую загрузку — 11 строк, все
  `cap=60 ... Not charging ... health=Good ... hold=1`, температура
  27.5–27.7 °C. Более длинная история недоступна: журнал volatile (32 МБ в
  RAM) и уже прокрутился из-за отладочного printk ядра.
- **Остаток заряда**: `charge_counter=2 131 500` мкА·ч = **2.1315 А·ч**, что
  составляет 60,9 % от `charge_full=3 500 000` мкА·ч (3500 мА·ч) и совпадает
  с `capacity=60`. `charge_now=1` в sysfs — служебное/некорректное значение
  драйвера Samsung, ориентироваться нужно на `charge_counter` и `fg_capacity`
  (`0x0dac` = 3500 мА·ч). `charge_full` равен `charge_full_design`
  (3500 мА·ч), `health=Good`.
- **Счётчик циклов недоступен**: `battery_cycle=-1`, `fg_cycle=0` — топливный
  контроллер Samsung не отдаёт число циклов в этом ядре/режиме. Поэтому
  оценивать износ АКБ приходится по `health`, полной ёмкости, напряжению,
  температуре и стабильности поведения; по этим признакам батарея в норме.
  Физически проверить отсутствие вздутия можно только осмотром корпуса.

Итог по питанию: UPS-режим работает как запланировано — заряд не гоняется до
100 %, в окне 50–60 % держится `Not charging`, температура низкая, аварийных
событий нет.

## Температуры

| Зона | Значение |
|---|---|
| `mtktscpu` (CPU) | 32.6 °C |
| `mtktsAP` | 30.0 °C |
| `mtktspmic` (PMIC) | 30.5 °C |
| `battery` | 27.6 °C |

Зоны со значением `-127000` (`tzts9`, `tzimgs*`, `mtktspa`) — неподключённые
датчики, это нормально. Троттлинга и перегрева нет.


## Сервисы, сеть, Docker

```
a41-upsd=active a41-powerkey=active a41-screeninfo=active a41-screen=active
a41-wmt-launcher=active a41-wifi=inactive docker=active systemd-logind=active
chrony=active systemd-networkd=active ssh=active

● systemd-networkd-wait-online.service loaded failed failed Wait for Network to be Configured
```

- Все основные сервисы активны; `a41-wifi` inactive, потому что Wi-Fi сейчас не
  подключён (`iw dev wlan0 link` → `Not connected`, `wlan0` DOWN). Основной
  маршрут — проводной USB-Ethernet; `rndis0` DOWN, потому что телефон в режиме
  USB-хоста с хабом (ожидаемо). `a41-wmt-launcher` при этом active.
- `systemd-networkd-wait-online.service` упал на раннем старте (сеть ещё не
  поднята); на текущую работу не влияет. Если хочется нулевой
  `systemctl --failed`, юнит можно замаскировать
  (`systemctl mask systemd-networkd-wait-online.service`), но это косметика.
- Сеть: `enxfc1928617480` UP `192.168.1.11/24`, default via `192.168.1.1`
  metric 100; `docker0` `172.17.0.1/16` + veth контейнера; SSH слушает `:22`,
  FlareSolverr — `127.0.0.1:8191`.
- Docker: контейнер `flaresolverr` (`ghcr.io/flaresolverr/flaresolverr`) up
  2 days, порты `127.0.0.1:8191->8191/tcp` и `8192/tcp`. Проверка:
  `GET http://127.0.0.1:8191/` → **200**,
  `{"msg": "FlareSolverr is ready!", "version": "3.5.2", ...}`. Лог контейнера
  всего 2.9 КБ (лимиты `json-file` 10 МБ × 3 работают); в `/var/lib/docker`
  лежат образы `flaresolverr` (778 МБ), тестовые `hello-world` и `alpine:3.19`
  (их можно удалить: `docker rmi hello-world alpine:3.19`).
- TorrentAssistant: `/opt/torrentassistant/TorrentAssistant.Bot` запущен
  (PID 4451, ~4.9 % RSS); отдельных слушающих портов у него нет.
- В журнале есть только известные сообщения драйверов: `power_supply
  s2mu106-fuelgauge: driver failed to report 'online' property: -22`,
  `s2mu106_get_ocv: soc (6099) ...`, `pam_env(sshd:session): Unable to open env
  file: /etc/default/locale` (нет файла локали). Это не ошибки памяти/диска.
  Чистая выборка `dmesg` по `I/O error`, `EXT4-fs error`, `Out of memory`,
  `Bad page`, `mmc0: error/timeout`, `hardware error`, `ECC` дала **0 строк**.

## Время

```
$ chronyc -n tracking
Reference ID    : 5CFF7E04 (92.255.126.4)
Stratum         : 3
System time     : 0.000165846 seconds fast of NTP time
Last offset     : -0.000023398 seconds
RMS offset      : 0.000076014 seconds
$ hwclock -r
2026-12-18 09:33:50.818557+03:00
```

Часы синхронизированы (расхождение ~0.17 мс), RTC записан и совпадает с
системным временем; после перезагрузки время/HTTPS должны быть в порядке.

## Как повторить проверку

```sh
# eMMC: ресурс и счётчик записи (7-й столбец — sectors written)
cat /sys/block/mmcblk0/device/life_time /sys/block/mmcblk0/device/pre_eol_info
awk '{print $7}' /sys/block/mmcblk0/stat; sleep 60; awk '{print $7}' /sys/block/mmcblk0/stat

# батарея / UPS
cat /run/a41-upsd.state
for a in capacity status health temp voltage_now batt_current_ua_now \
         charge_counter charge_full charge_full_design fg_capacity store_mode \
         batt_charge_disable; do printf '%s=%s\n' "$a" \
         "$(cat /sys/class/power_supply/battery/$a 2>/dev/null)"; done
journalctl -b -u a41-upsd --no-pager | tail -20

# память, нагрузка, ошибки
free -m; cat /proc/swaps; vmstat 1 5
ps -eo stat | awk '$1 ~ /^D/ {n++} END {print "D_count=" n+0}'
dmesg | grep -icE 'I/O error|EXT4-fs error|Out of memory|Bad page|mmc0: (error|timeout)'

# сервисы, сеть, Docker
systemctl --failed --no-pager; ip -br addr; ip route
docker ps; curl -sS http://127.0.0.1:8191/
chronyc -n tracking | head -5; hwclock -r
```

Журнал хранится только в RAM, поэтому после перезагрузки история пропадёт;
для долговременного наблюдения снимайте эти команды по cron/SSH и сохраняйте
результат на хосте. См. также `docs/11-storage.md` (ресурс eMMC),
`docs/07-power.md` (UPS/батарея), `docs/10-docker.md` (Docker/FlareSolverr).

