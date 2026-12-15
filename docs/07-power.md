# Кнопка Power на A41: рабочая цепочка PMIC MT6358 → evdev → poweroff

Дата: 2026-12-12 (обновлено 2026-12-15). Проверено на живом устройстве (Debian 12,
ядро 4.14.186 #55, `a41`).

## Итог

Кнопка Power доходит до userspace на штатном коде ядра: `pmic_irq` запрашивает
IRQ `pwrkey`, `kpd` их обрабатывает и отдаёт в evdev код `116` (`KEY_POWER`).
Userspace-обработчик — `/usr/local/bin/a41-powerkey.pl` (unit
`a41-powerkey.service`): он слушает evdev и по **удержанию** `KEY_POWER`
(по умолчанию 2 с) вызывает `systemctl poweroff`, а по **короткому нажатию**
переключает экран (`a41-screen.sh toggle`, раздел «Короткое нажатие — вкл/выкл
экрана»).

Важно: штатный `systemd-logind` в образе **присутствует** (бинарник и юнит
есть), но в минимальном образе без D-Bus его юнит пропускается по
`ConditionPathExists=|/lib/systemd/system/dbus.service` /
`dbus-broker.service`. Как только D-Bus появляется (например, с пакетом
`docker.io`), logind запускается и тоже слушает `mtk-kpd`; его действие по
умолчанию `HandlePowerKey=poweroff` выключает телефон сразу при нажатии.
Поэтому для него заранее установлен drop-in
`/etc/systemd/logind.conf.d/10-a41-powerkey.conf` с
`HandlePowerKey=ignore` и `HandlePowerKeyLongPress=ignore` (см. раздел
«Почему logind выключал телефон»).

Одно исправление в ядре всё же понадобилось — `mt_power_off()` не снимал
питание, из-за чего любое выключение превращалось в перезагрузку
(подробности ниже, раздел «Не „выключение“, а ребут»).

## Цепочка событий при нажатии

| # | Что происходит | Где в исходниках |
|---|---|---|
| 1 | PMIC MT6358 фиксирует нажатие и поднимает IRQ `pwrkey` (hwirq 48), отпускание — `pwrkey_r` (hwirq 50) | DT `pwrap@1000d000/mt6358-pmic`, `interrupt-names = "pwrkey", "pwrkey_r", ...`; hwirq-номера — `include/dt-bindings/mfd/mt6358-irq.h` (`INT_PWRKEY 48`, `INT_PWRKEY_R 50`) |
| 2 | Домен `mt6358-irq` разворачивает вложенный (nested) IRQ, состояние видно в `/proc/interrupts` | `drivers/mfd/mt6358-core.c`, `handle_nested_irq()` |
| 3 | `key_int_handler()` запрошен как threaded IRQ для всех четырёх «кнопочных» линий | `PMIC_EINT_SETTING()` в `drivers/misc/mediatek/pmic/mt6358/v1/pmic_irq.c:310`, вызов — `drivers/misc/mediatek/pmic/common/upmu.c:604` (probe `mt-pmic`) |
| 4 | Внутри обработчика `hwirq == INT_PWRKEY` → `kpd_pwrkey_pmic_handler(1/0)` (скомпилировано, т.к. `CONFIG_KPD_PWRKEY_USE_PMIC=y`) | `pmic_irq.c:51` (условие `#if !defined(CONFIG_FPGA_EARLY_PORTING) && defined(CONFIG_KPD_PWRKEY_USE_PMIC)`), `configs/a41-target.config:2453` |
| 5 | `kpd` печатает и зовёт платформенный HAL | `drivers/input/keyboard/mediatek/kpd.c:155` |
| 6 | HAL отдаёт клавишу в evdev-устройство `mtk-kpd` | `drivers/input/keyboard/mediatek/mt6768/hal_kpd.c:189` — `input_report_key(kpd_input_dev, kpd_dts_data.kpd_sw_pwrkey, pressed)` |
| 7 | Код клавиши берётся из DT: `mediatek,kpd-sw-pwrkey = <116>`; под тем же конфигом `kpd` регистрирует его в `keybit` | `arch/arm64/boot/dts/mediatek/k68v1_64_titan/gpio01_a41.dtsi:534`, `kpd.c:399` |
| 8 | В `/dev/input/eventN` (`name = mtk-kpd`) появляется `type=1 code=116 value=1`, затем `value=0` | — |
| 9 | Демон видит `116/1`; отпускание раньше порога — переключение экрана, удержание — `systemctl poweroff` → штатное завершение systemd → `pm_power_off` гасит PWRHOLD у MT6358 | `rootfs/overlay/usr/local/bin/a41-powerkey.pl` |

Важно: нажатие идёт **не** через матрицу клавиатуры. `kpd` специально обнуляет
матричный код 8 (`kpd_keymap[8] = 0`, `kpd.c:400`), потому что `kpd-hw-pwrkey = <8>`
в DT — это «заглушка», а реальное нажатие приходит из PMIC отдельной функцией.
Поэтому в `/proc/interrupts` тикает `mt6358-irq 48 pwrkey`, а счётчики EINT
клавиатуры (`RG_EINT_STA`) при этом не меняются.

## Почему раньше казалось, что кнопка мертва

1. `kpd_print()` — это `pr_debug` под флагом `kpd_klog_en` (`kpd.h:64`), который
   по умолчанию `0` (`kpd.c:326-333`, включается только при `CONFIG_MTK_ENG_BUILD`).
   Плюс сам `pr_debug` требует `CONFIG_DYNAMIC_DEBUG`. Итог: в `dmesg` **ни одной**
   строки про нажатие, хотя обработчик честно отрабатывает.
2. Отдельный вывод: `IRQLOG()`/`PMICLOG()` в `pmic_irq.c` тоже отключены
   (`loglevel=3` + макросы), так что «тишина в логах» ничего не доказывает.
3. Счётчики в `/proc/interrupts` растут **только в момент нажатия** — если
   смотреть их до и после «тихого» окна теста, легко принять нулевой прирост
   за неработающий путь.

## Как проверить за минуту

```sh
# 1) состояние до нажатия (колонки — по CPU)
grep -E 'mt6358-irq +(48|50) ' /proc/interrupts

# 2) слушаем все evdev-устройства 30 секунд (скрипт из репозитория)
#    /tmp — tmpfs: после перезагрузки файл надо залить снова
./scripts/acm-push.sh --file scripts/evtest-lite.pl /tmp/evtest-lite.pl
perl /tmp/evtest-lite.pl 30

# 3) коротко нажимаем Power и читаем вывод
```

Ожидаемо в логе: строка вида
`12:34:56 event2:mtk-kpd KEY type=1 code=116 value=1`, затем `value=0`,
а счётчик `mt6358-irq 48 pwrkey` увеличивается на 1 (и `50 pwrkey_r` — тоже).

Если нужно увидеть `kpd`-логи в `dmesg`:

```sh
mount -t debugfs none /sys/kernel/debug 2>/dev/null
echo 1 > /sys/kernel/debug/keypad/debug                 # kpd_klog_en = 1
echo -n 'file kpd.c +p; file hal_kpd.c +p' > /sys/kernel/debug/dynamic_debug/control
dmesg | grep 'kpd:'
```

## Проверено на устройстве (выдержки из журнала)

Загрузка Debian, `a41-powerkey.service` активен, один короткий нажим Power.
`journalctl -b -1` (предыдущая загрузка) показал ровно эту последовательность:

```
22:53:00.192625 kernel: (0)[123:irq/172-mt6358-]mt6358-pmic 1000d000.pwrap:mt6358-pmic:
                          Reg[0x91c]=0x1,name=pwrkey,hwirq=48,type=4
22:53:00.193347 kernel: (1)[55:kworker/u17:0] [Input Booster]  IB Trigger Press :: IB Uniq Id(0)
22:53:00.193573 perl[504]: a41-powerkey: mtk-kpd: code=116 value=1 <== целевая
22:53:00.193573 perl[504]: a41-powerkey: выполняю: /usr/bin/systemctl poweroff
22:53:00.201010 systemctl[789]: Failed to connect to bus: No such file or directory
22:53:00.222496 systemd[1]: Stopped target multi-user.target - Multi-User System.
22:53:00.374409 systemd[1]: Reached target poweroff.target - System Power Off.
22:53:00.374541 systemd[1]: Shutting down.
```

Плюс из консоли ядра (`out/logs/acm-console.log`, t≈1491 с):

```
[ 1491.928417] (0)[1:systemd-shutdow]mmc0: mq->flags: 2, ... q->in_flight (0, 0)
```

Проверка evdev тем же нажатием, но **при остановленном демоне**
(`systemctl stop a41-powerkey`, чтобы телефон не выключился),
`perl /tmp/evtest-lite.pl 150`:

```
22:53:39 слушаю /dev/input/event2 (mtk-kpd)
22:54:34 event2:mtk-kpd KEY type=1 code=116 value=1
22:54:34 event2:mtk-kpd KEY type=1 code=116 value=0
```

### Что означают «страшные» строки

* `Reg[0x91c]=0x1,name=pwrkey,hwirq=48,type=4` — это `dev_info()` в
  `drivers/mfd/mt6358-core.c:186`, печатается на **каждый** IRQ PMIC. Самая
  быстрая проверка «кнопка жива»: строка появляется в `dmesg`/консоли в момент
  нажатия. `0x91c` — регистр статуса `SP_TOP`, `type=4` — `IRQ_TYPE_LEVEL_HIGH`.
* `[Input Booster] IB Trigger Press` — MTK-шный «бустер» ввода реагирует на
  `KEY_POWER` (подтверждает, что событие дошло до input-слоя).
* `systemctl[789]: Failed to connect to bus: No such file or directory` —
  **безвредно**. В образе нет `dbus` (`/run/dbus/` отсутствует), поэтому
  `systemctl` работает с PID 1 через `/run/systemd/private` (он есть), а
  сообщение приходит из необязательной проверки ингибиторов через logind.
  Задача `poweroff.target` при этом уже поставлена — выключение началось через
  20 мс.
* Если демон остановлен, нажатие всё равно даёт `code=116` и рост счётчика
  `mt6358-irq 48 pwrkey`, но телефон не выключается. Это не «кнопка не
  реагирует» — так и должно быть.

Проверено после перезагрузки: `systemctl is-enabled a41-powerkey` → `enabled`,
`systemctl is-active` → `active`, в `journalctl -u a41-powerkey -b -1` — строка
`выполняю: /usr/bin/systemctl poweroff` (см. выдержку выше).

## Демон `a41-powerkey.pl` (userspace)

Файлы в оверлее:

| Файл | Назначение |
|---|---|
| `rootfs/overlay/usr/local/bin/a41-powerkey.pl` | слушает evdev-устройства клавиатуры (`mtk-kpd`, `keypad`, `pmic`, `pwrkey`): короткое нажатие `KEY_POWER` → `a41-screen.sh toggle`, удержание → `systemctl poweroff` |
| `rootfs/overlay/etc/systemd/system/a41-powerkey.service` | `Type=simple`, `Restart=always`, `DefaultDependencies=no` |
| `rootfs/overlay/etc/systemd/system/multi-user.target.wants/a41-powerkey.service` | symlink → сервис включён из коробки |
| `rootfs/overlay/etc/systemd/logind.conf.d/10-a41-powerkey.conf` | `HandlePowerKey=ignore`, `HandlePowerKeyLongPress=ignore` — `systemd-logind` не перехватывает кнопку |

Опции демона: `--code N` (доп. код клавиши), `--dev event2|mtk-kpd` (ограничить
устройство), `--action 'команда'`, `--screen-cmd /путь` (скрипт экрана, по
умолчанию `/usr/local/sbin/a41-screen.sh`), `--dry-run`, `--verbose`.

Ручная установка на живой системе (если оверлей ещё не в образе):

```sh
install -m 0755 a41-powerkey.pl /usr/local/bin/a41-powerkey.pl
install -m 0644 a41-powerkey.service /etc/systemd/system/
ln -sf ../a41-powerkey.service /etc/systemd/system/multi-user.target.wants/
systemctl daemon-reload && systemctl enable --now a41-powerkey
systemctl status a41-powerkey --no-pager
journalctl -u a41-powerkey -b --no-pager | tail
```

## Короткое нажатие — вкл/выкл экрана (добавлено 2026-12-15)

Логика демона `a41-powerkey.pl`:

| Действие | Что происходит |
|---|---|
| короткое нажатие (отпускание раньше `--hold`, по умолчанию 2 с) | `/usr/local/sbin/a41-screen.sh toggle` — экран включается/выключается |
| удержание ≥ `--hold` | `systemctl poweroff` (как и раньше) |

Дисплей гасится штатным `fb_blank` через sysfs:

```sh
echo 4 > /sys/class/graphics/fb0/blank   # POWERDOWN → mtkfb_blank → mtkfb_early_suspend
echo 0 > /sys/class/graphics/fb0/blank   # UNBLANK  → mtkfb_blank → mtkfb_late_resume
```

`mtkfb_blank()` (`drivers/misc/mediatek/video/mt6768/videox/mtkfb.c:267`) на
`FB_BLANK_POWERDOWN` усыпляет панель (`ea8076` Sleep In + Display Off), на
`FB_BLANK_UNBLANK` будит её обратно (`ea8076_init` + `displayon`); кадровый
буфер в RAM сохраняется, поэтому после включения виден тот же кадр. В `dmesg`
видны обе строки: `mtkfb_blank + blank_mode: 4, POWERDOWN` и
`mtkfb_blank + blank_mode: 0, UNBLANK`.

Прочитать состояние нельзя: `show_blank()` в этом ядре пропатчен
(`drivers/video/fbdev/core/fbsysfs.c` — `return 0;`), поэтому состояние хранит
сам `/usr/local/sbin/a41-screen.sh` в `/run/a41-screen.state` (`on`/`off`;
tmpfs — после загрузки считается, что экран включён).

Яркость: индекс шкалы панели `0..255` = UI-слайдер (255 = 100%), `256..365` —
HBM-буст; `actual_brightness` — сырое значение таблицы (≈ индекс × 3.5).
`a41-screen.sh` выставляет `DIM=64` (≈ 25%, 91 нит) при загрузке и при каждом
включении экрана.

Почему свой юнит, а не `systemd-backlight`: штатный сервис сохраняет
`actual_brightness` (напр. `319`) и при загрузке пишет его в `brightness` —
панель стартует на ~87% (HBM). Поэтому `systemd-backlight@.service`
замаскирован (`rootfs/build.sh`), сохранённое значение удаляется, а на загрузке
`a41-screen.service` (oneshot, `After=multi-user.target`) делает
`a41-screen.sh boot`: яркость `DIM` + гасит экран (`fb0/blank=4`), чтобы
статические строки лога в `a41_screenlog` не жгли OLED до первого нажатия.

### Почему logind выключал телефон

Симптом: короткое нажатие Power полностью выключает телефон (а не гасит
экран), следующее нажатие — холодная загрузка. В журнале при этом нет строк
`a41-powerkey`, зато `systemd-logind` пишет `Watching system buttons on
/dev/input/event2 (mtk-kpd)`.

Причина: Debian-пакет `systemd` включает `systemd-logind.service`, и он
слушает `KEY_POWER` параллельно с `a41-powerkey.pl`. По умолчанию
`HandlePowerKey=poweroff`, причём logind срабатывает **сразу по нажатию**, не
дожидаясь отпускания — демон не успевает отличить короткий нажим от удержания.

В чистом минимальном образе `systemd-logind.service` не запускается: в нём нет
D-Bus, и условие `ConditionPathExists=|/lib/systemd/system/dbus.service` /
`dbus-broker.service` не выполнено (`systemctl status systemd-logind` →
`inactive (dead)`, `start condition failed`). Поэтому симптом появляется после
установки пакетов с D-Bus — на рабочем телефоне это произошло вместе с
`docker.io`. Drop-in лежит в образе заранее и вступает в силу, как только logind
стартует.

Лечение — drop-in (в оверлее и в образе):

```ini
# /etc/systemd/logind.conf.d/10-a41-powerkey.conf
[Login]
HandlePowerKey=ignore
HandlePowerKeyLongPress=ignore
```

Применить на живой системе без разрыва SSH-сессий (logind перечитывает
конфиг по `SIGHUP`, см. `man 8 systemd-logind.service`):

```sh
systemctl kill -s HUP systemd-logind
journalctl -u systemd-logind -b --no-pager | tail   # «Config file reloaded.»
```

Проверка вручную:

```sh
/usr/local/sbin/a41-screen.sh state     # on|off
/usr/local/sbin/a41-screen.sh toggle    # то же, что короткий нажим Power
journalctl -u a41-powerkey -b --no-pager | tail   # «переключаю экран: ... toggle»
dmesg | grep mtkfb_blank | tail -2                # blank_mode: 0 / 4
systemctl is-enabled systemd-backlight@.service   # masked
grep -E '^HandlePowerKey' /etc/systemd/logind.conf.d/10-a41-powerkey.conf
```

### Что видно на экране: сеть, IP, батарея (`a41-screeninfo`, добавлено 2026-12-15)

Экран показывает текст консоли ядра (`a41_screenlog`), а живой
`console_loglevel=3` пропускает на консоль только приоритеты 0..2. Поэтому
`/usr/local/bin/a41-screeninfo.pl` (юнит `a41-screeninfo.service`) пишет в
`/dev/kmsg` короткие ASCII-строки уровнем `<2>` (KERN_CRIT) — так же, как
`msg()` в initramfs:

| Строка | Событие |
|---|---|
| `a41: net rndis0 up 172.16.42.2` | линк поднялся (или уже поднят при старте демона) и получен IPv4 |
| `a41: net wlan0 up no-ip` | линк есть, адреса ещё нет (ассоциация/DHCP) |
| `a41: net wlan0 ip 192.168.1.57` | адрес появился/сменился позже |
| `a41: net wlan0 ip none` / `down` / `gone` | адрес снят / линк опустился / интерфейс исчез |
| `a41: bat 94% Not charging 27.1C` | батарея: заряд, режим, температура — раз в `--bat-interval` (300 с) и сразу при смене режима |

Наблюдаются `wlan0`, `rndis0`, `eth*`, `enx*`, `usb*` (виртуальные MTK-интерфейсы
`rmnet*`, `ccmni*`, `ifb*`, `p2p0` и т.п. пропускаются). Опции демона:
`--bat-interval SEC` (0 — только при смене режима), `--poll SEC` (5), `--once`,
`--dry-run`, `--verbose`.

Почему строки короткие (≤ ~33 симв.) и латиницей: `sl_write()` рисует только
ASCII `0x20..0x7e` (UTF-8 кириллица отбрасывается) и переносит на 67-м
символе, а printk добавляет префикс `[ время]  (cpu)[pid:comm]` (~30 символов;
в юните процесс запускается как `perl script.pl`, поэтому comm = `perl`).

Проверка:

```sh
systemctl status a41-screeninfo --no-pager | head -5
journalctl -u a41-screeninfo -b --no-pager | tail   # что отправлено на экран
dmesg | grep 'a41: ' | tail                          # то же в ядре/консоли
/usr/local/bin/a41-screeninfo.pl --once --dry-run    # снимок в stdout, без /dev/kmsg
```

Строки попадают и в консоль `ttyGS0` (она тоже в `console=`), и в журнал.
Экран по умолчанию погашен (`a41-screen.sh off`), но `a41_screenlog` продолжает
рисовать кадры (`pk=` растёт), так что после включения кнопкой виден уже
актуальный текст. Детали драйвера и ограничения формата — `docs/02-kernel.md`.

## Чего делать НЕ нужно

Промежуточная попытка «свой драйвер» (`drivers/misc/a41_pwrkey.c`, собирался
как `obj-y += a41_pwrkey.o` в `drivers/misc/Makefile`) **откачена**:

* hwirq 48/50 уже заняты `pmic_irq` — `devm_request_threaded_irq()` там вызван
  **без** `IRQF_SHARED`, поэтому второй запрос вернул бы `-EBUSY`;
* даже при успехе получилось бы два evdev-потока `KEY_POWER` (двойное событие);
* отдельная «задержка взвода» (2 с) против «залипших» PMIC-событий не нужна:
  статус PMIC читается по факту нажатия, а не как уровневая «защёлка».

Правки ядра для самой кнопки Power не требуются; `out/Image.gz` и `out/boot.img`
пересобраны **без** этого драйвера (в `System.map`/`vmlinux` нет `a41-pwrkey`).
Отдельный драйвер не нужен и сейчас: кнопка целиком обрабатывается
`pmic_irq` → `kpd` → evdev → `a41-powerkey.pl`.

## Не «выключение», а ребут: причина найдена 2026-12-13

Симптом: после «выключения» телефон **сразу** загружается снова
(`androidboot.bootreason=kernel_panic` в `/proc/cmdline`).

Что показал ram console (`/proc/last_kmsg`, загрузка, которая «выключилась»):

```
[  140.650294]  (0)[1:systemd-shutdow]reboot: Power down
[  140.6505xx]  (0)[1:systemd-shutdow]mt6358_misc: mt_power_off          <- dump_stack()
[  140.65xxxx]  (0)[1:systemd-shutdow]mt6358_misc: clear lpsd solution
[  140.651618]  (0)[1:systemd-shutdow]mt6358_misc: mt_power_off: RTC_AL_MASK= 0x10 RTC_IRQ_EN= 0xc
```

`mt_power_off()` (он же `pm_power_off`, выбран по DT `apply-lpsd-solution`)
доходил до конца и **возвращался**: питание не снималось. Дальше
`systemd-shutdown` дорабатывал, PID 1 выходил, ядро паниковало, и
Samsung-овский reset-loop грузил телефон заново — визуально «не выключается,
а перезагружается».

### Что именно не работает

`drivers/mfd/mt6358-misc.c:mt_power_off()` перед записью `RG_PWRHOLD = 0`
делал «MTK-магию»: `TOP_TMA_KEY = 0x9CA7` → `RG_SDN_DLY_ENB = 0` →
`TOP_TMA_KEY = 0`. На этом устройстве после этой последовательности запись
`PPCCTL0` молча не срабатывает.

### Проверка на живом устройстве (без перепрошивки)

У драйвера `mt-pmic` есть sysfs-отладочный узел `pmic_access` (hex):
`echo "<addr> <val>" > pmic_access` — запись, `echo "<addr>" > pmic_access`
+ `cat pmic_access` — чтение (`docs`-путь:
`/sys/bus/platform/devices/1000d000.pwrap:mt6358-pmic/mt-pmic/pmic_access`).

```
# PWRHOLD (PPCCTL0, 0xa08, бит 0) = 1  — питание держится
echo a08 > pmic_access; cat pmic_access      # 0x1
# снимаем бит — телефон мгновенно гаснет
echo "a08 0" > pmic_access
```

Результат: питание снимается **мгновенно** — журнал предыдущей загрузки
обрывается ровно на чтении `0xa08`, записи `a08 0` в нём уже нет.
То есть железо исправно, виновата последовательность в `mt_power_off()`.

### Исправление в ядре

`mt_power_off()` переписан: только снятие `RG_PWRHOLD` (+ чтение обратно для
контроля), без `TOP_TMA_KEY`/`RG_SDN_DLY_ENB` и без RTC-lpsd-части.
Всё логируется через `pr_emerg` (видно при `loglevel=3`):

```
mt6358_misc: mt_power_off: start, clear RG_PWRHOLD (PPCCTL0=0xa08)
mt6358_misc: mt_power_off: attempt 1, RG_PWRHOLD=0
```

Если питание почему-то не ушло, функция **не возвращает управление**
(иначе PID 1 выйдет → паника → ребут): печатает
`still powered on, spinning (hold PWRKEY ~10s)` и крутится в `mdelay()`.

### Поведение кнопки

Демон `a41-powerkey.pl` теперь реагирует **только на удержание**:

| Действие | Результат |
|---|---|
| короткое нажатие (< `--hold`, по умолчанию 2 с) | ничего (в журнале `отпущена через 0.3xx с — ничего не делаю`) |
| удержание ≥ `--hold` | `systemctl poweroff` → корректное выключение |
| удержание > 10 с | аппаратный сброс PMIC (`RG_PWRKEY_RST_EN`), демон не участвует |

Таблица важна: раньше демон срабатывал на `value=1` (само нажатие), поэтому
**любое** короткое касание запускало выключение.

### Проверено на устройстве 2026-12-13 (ядро #55)

Журнал демона, оба нажатия подряд:

```
22:50:35 a41-powerkey: mtk-kpd: KEY_POWER нажата (code=116), жду 2.0 с удержания
22:50:35 a41-powerkey: mtk-kpd: отпущена через 0.157 с — короче 2.0 с, ничего не делаю
22:50:40 a41-powerkey: mtk-kpd: KEY_POWER нажата (code=116), жду 2.0 с удержания
22:50:42 a41-powerkey: удержание 2.00 с (порог 2.0 с) — выключаю
22:50:42 a41-powerkey: выполняю: /usr/bin/systemctl poweroff
```

Короткое нажатие телефон не выключило (сессия продолжилась), удержание — выключило.
Ram console той загрузки:

```
<0>[  110.880203]  (0)[1:systemd-shutdow]reboot: Power down
<0>[  110.880423] -(0)[1:systemd-shutdow]mt6358_misc: mt_power_off: start, clear RG_PWRHOLD (PPCCTL0=0xa08)
```

Строки `attempt 1, RG_PWRHOLD=…` нет — питание ушло на первой записи, до `mdelay(100)`
дело не дошло. Признака паники в следующей загрузке тоже нет
(`androidboot.bootreason` больше не `kernel_panic`).

### Если кабель подключён

Наблюдения на устройстве (2026-12-13):

* **Выключение без кабеля** — телефон остаётся выключенным, как и задумано.
* **Вставка кабеля после выключения** — AP стартует сам: PMIC видит VBUS и
  загрузчик поднимает систему (в ram console следующей загрузки `androidboot.bootreason`
  уже не `kernel_panic`, а признак старта от питания/кнопки). Это поведение
  загрузчика, ядро на него не влияет: `mt_power_off()` питание снял, дальше
  решает PMIC/LK.
* **Выключение с кабелем, кнопку продолжают держать** — питание снимается на
  пороге 2 с, но остаток удержания с VBUS поднимает AP снова
  (`androidboot.bootreason=reboot_longkey`). Поэтому отпускать кнопку нужно
  сразу, как только погас экран.

Снятие `RG_PWRHOLD` при вставленном USB-кабеле гасит AP, но PMIC/загрузчик
сразу поднимают его снова (VBUS). Для проверки «остаётся выключенным»
отключайте кабель перед долгим нажатием.

## Зависший shutdown из-за `a41-wmt-launcher` без firmware (2026-12-14)

Симптом: удержание Power срабатывает (`удержание 2.00 с — выключаю`,
`systemctl poweroff`), systemd начинает штатный shutdown, на экране идут
сообщения остановки служб, но телефон зависает: SSH перестаёт отвечать, ping
ещё идёт, питания нет. В USB-консоли:

```
systemd-shutdown[1]: Waiting for process: 508 (perl)
...
WARNING: CPU: 1 PID: 508 at drivers/base/driver.c:191 driver_unregister
Unexpected driver unregister!
... platform_driver_unregister <- mtk_wcn_consys_hw_deinit <- wmt_plat_deinit
    <- wmt_lib_deinit <- mtk_wcn_common_drv_init <- wmt_detect_unlocked_ioctl
Unable to handle kernel NULL pointer dereference at virtual address 00000000
pc : __list_del_entry_valid+0x2c/0xf0
lr : unregister_syscore_ops+0x28/0x64
```

Причина: `a41-wmt-launcher.pl` безусловно вызывал `COMBO_IOCTL_DO_MODULE_INIT`
(`wmt_detect_init()`). В публичном образе нет `WMT_SOC.cfg`, поэтому
`wmt_lib_init()` падал на `wmt_conf_read_file()` **до** `wmt_plat_init()`, а
error-path `WMT_init()` всё равно звал `wmt_lib_deinit()` →
`wmt_plat_deinit()` → `mtk_wcn_consys_hw_deinit()`, который делал
`platform_driver_unregister()` и `unregister_syscore_ops()` для ещё не
зарегистрированных структур. Процесс `perl` застревал в ioctl, и
`systemd-shutdown` не мог завершить выключение (плюс Oops в ядре).

Исправление (2026-12-14):

* rootfs: `a41-wmt-launcher.pl` перед `wmt_detect_init()` проверяет
  `WMT_SOC.cfg`, `WIFI_RAM_CODE_*` и все `soc1_0_*_hdr.bin`; без них выходит с
  кодом 0. В `a41-wmt-launcher.service` те же файлы проверяются
  `ConditionPathExists=`, `Restart=on-failure`; в `a41-wmt-launcher.service` и
  `a41-powerkey.service` добавлены `Conflicts=shutdown.target` и
  `Before=shutdown.target` (при `DefaultDependencies=no` без них сервисы не
  останавливались перед shutdown).
* ядро #59: в `wmt_lib.c` введён `g_wmt_lib_initialized` (deinit — no-op, если
  init не дошёл до успеха), в `mtk_wcn_consys_hw.c` —
  `g_wmt_dev_drv_registered` / `g_wmt_dbg_syscore_registered` (дерегистрация
  только реально зарегистрированного).

Проверено на устройстве 2026-12-14 (ядро `4.14.186 #59`): после прошивки
`a41-wmt-launcher.service` пропущен (`ConditionPathExists=... was not met`),
`systemctl --failed` пуст; удержание Power 3 с:

```
a41-powerkey: удержание 2.00 с (порог 2.0 с) — выключаю
a41-powerkey: выполняю: /usr/bin/systemctl poweroff
systemd[1]: Stopped a41-powerkey.service ...
systemd-shutdown[1]: Syncing filesystems and block devices.
systemd-shutdown[1]: Sending SIGTERM to remaining processes...
reboot: Power down
mt6358_misc: mt_power_off: start, clear RG_PWRHOLD (PPCCTL0=0xa08)
```

Ни `Waiting for process`, ни `Oops`/`unregister_syscore_ops` в этой загрузке нет.
При подключённом USB-кабеле и удержании кнопки загрузчик после `Power down`
снова поднимает AP с `androidboot.bootreason=reboot_longkey` (см. раздел «Если
кабель подключён»); для проверки «остаётся выключенным» отключайте кабель.

## Ограничения и что учесть дальше

* **Долгое удержание (>10 с)** по-прежнему даёт аппаратный сброс PMIC
  (`RG_PWRKEY_RST_EN`) — это поведение железа, демон на него не влияет.
  `CONFIG_KPD_PMIC_LPRST_TD=0` отключает только «долгое нажатие» на стороне `kpd`.
* Демон завершает работу сразу после `systemctl poweroff` (`$fired`), повторных
  вызовов не будет; при shutdown его штатно останавливает systemd
  (`Conflicts=shutdown.target` / `Before=shutdown.target`), а `Restart=always`
  перезапустит его при отмене выключения.
* `/tmp` на устройстве — tmpfs: логи `evtest-lite.pl` после выключения теряются,
  поэтому итог проверки фиксируйте сразу (`cat /tmp/pwr.log` до poweroff).
* Проверка после перезагрузки: `systemctl is-enabled a41-powerkey` → `enabled`,
  `journalctl -u a41-powerkey -b -1` → строка `выполняю: /usr/bin/systemctl poweroff`.

## UPS-режим: щадящая зарядка и температурная защита (2026-12-15)

Цель: использовать батарею A41 как маленький UPS — система питается от
USB/зарядки, батарея не «добивается» до 100 % постоянным trickle-током,
заряд щадящий, перегрев/холод блокируют заряд, а при аварии система мягко
выключается (`systemctl poweroff`).

Реализованы **два контура**, дублирующие друг друга:

### Контур 2 — ядро (`sec_battery`, работает и без демона)

* `configs/a41-fragment.config`: `CONFIG_STORE_MODE=y` — при probe
  `sec_battery` включает `battery->store_mode = true`.
* Константы `A41_UPS_*` в `kernel-src/drivers/battery/common/sec_battery.h`:

| Параметр | Значение | Смысл |
|---|---|---|
| `A41_UPS_SOC_MAX` / `A41_UPS_SOC_MIN` | 60 / 50 % | окно SOC с гистерезисом |
| `A41_UPS_INPUT_POWER_MW` | 3000 мВт | лимит входа (~600 мА при 5 В) |
| `A41_UPS_CHARGE_CURRENT` | 500 мА | предел тока заряда (fcc) |
| `A41_UPS_TEMP_STOP` / `A41_UPS_TEMP_RESUME` | 45.0 / 43.0 °C | стоп зарядки / возврат |
| `A41_UPS_COOL_STOP_THRESH` | 0.0 °C | ниже/равно — зарядка запрещена |
| `A41_UPS_COOL_NORMAL_THRESH` | 10.0 °C | 0..10 °C — зона COOL3 |
| `A41_UPS_COOL_CURRENT` | 300 мА | ток в 0..10 °C |
| `A41_UPS_WARM_CURRENT` | 300 мА | ток в 42..45 °C |

* `sec_battery.c`:
  * `> 60 %` — `BUCK_OFF`: разряд системной нагрузкой до 60 % (телефон
    временно питается от АКБ; удобно, чтобы быстро уйти с 100 % на хранение);
  * на 60 % и ниже (до 50 %) — `CHARGING_OFF` (**float**: VBUS питает
    систему, АКБ не заряжается; в sysfs `status` = `Not charging`);
  * `<= 50 %` — `CHARGING` до 60 % с лимитами входа/fcc;
  * при `temperature >= 45.0 °C` (или `<= 0 °C`, или запросе демона
    `batt_charge_disable=1`) — `CHARGING_OFF` через голос `VOTER_UPS`:
    **VBUS остаётся**, система не переводится на АКБ; возврат при `<= 43.0 °C`;
  * в `set_charging_status` больше не показываем «Charging» на удержании.
* `sec_battery_thermal.c`: пороги `wire_*` перекрыты лестницей A41
  (0 °C стоп, 0..10 °C 300 мА, 42..45 °C 300 мА); все `BUCK_OFF` в обработке
  перегрева заменены на `CHARGING_OFF`, чтобы VBUS не пропадал.
* `sec_event_sysfs.c`: новый rw-атрибут
  `/sys/class/power_supply/battery/batt_charge_disable` (`1` — запретить
  зарядку, оставив VBUS; `0` — разрешить).

DTB при этом **не менялся**: в `boot.dtb` (из `boot.img`) узла `battery` нет,
реальная батарея приходит из стокового `dtbo` (в дереве: `store_mode` 70/60,
`temp_check_type=SEC_BATTERY_TEMP_CHECK_ADC`, `thermal_source=ADC`,
`wire_normal_warm_thresh=420`, `wire_warm_overheat_thresh=500`). Поэтому
параметры UPS заданы константами ядра, а не правкой DTB.

### Контур 1 — userspace `a41-upsd`

* `rootfs/overlay/usr/local/bin/a41-upsd` — Perl-демон (perl уже в образе);
* `rootfs/overlay/etc/a41-upsd.conf` — конфиг;
* `rootfs/overlay/etc/systemd/system/a41-upsd.service` + symlink в
  `multi-user.target.wants/`.

Демон опрашивает `capacity`, `temp`, `online`, `status`, `health`, пишет
`/run/a41-upsd.state`, логирует изменения в journal и:

* дублирует температурный стоп/холод в `batt_charge_disable` с гистерезисом
  (`TEMP_STOP=450` / `TEMP_RESUME=430`, `TEMP_COLD_STOP=0` /
  `TEMP_COLD_RESUME=20`, единицы 0.1 °C);
* при недоступности `temp` 3 цикла подряд включает аварийный запрет зарядки;
* если `store_mode=0` — пишет `1` (страховка, что ядро в store mode);
* при `temp >= TEMP_POWEROFF` (550 = 55.0 °C) — `systemctl poweroff`;
* при работе от батареи (`online` = 0/1 и `ac/online` = 0) и
  `capacity <= SHUTDOWN_SOC` (5 %) — `systemctl poweroff`;
* SOC-окно 50..60 % только отражает в состоянии/логах (окно держит ядро).

Проверка на устройстве:

```sh
systemctl status a41-upsd
cat /run/a41-upsd.state
journalctl -u a41-upsd -b
cat /sys/class/power_supply/battery/{store_mode,status,capacity,temp,batt_charge_disable}
perl /usr/local/bin/a41-upsd --once --dry-run
```

Проверка логики без реального перегрева (подставной sysfs):

```sh
perl /usr/local/bin/a41-upsd --sysfs /tmp/fake-battery --once --dry-run
```

Ожидаемое поведение после прошивки (батарея сейчас ~100 %): при включении
store mode ядро сначала разряжает АКБ системной нагрузкой до 60 %
(`BUCK_OFF`, в логе ядра `ups_hold=1`, `chg_mode=BUCK_OFF`), затем держит
float `CHARGING_OFF` и не заряжает, пока SOC не упадёт до 50 %; после этого
заряжает до 60 % током <=500 мА. Если зарядка запрещена по температуре,
`status=Not charging`, `batt_charge_disable=1`, но система остаётся на VBUS.

### Проверено на устройстве (2026-12-15, ядро `4.14.186 #63`)

* В образе `out/rootfs.img` демон/конфиг/юнит совпадают с оверлеем (md5),
  `a41-upsd.service` включён в `multi-user.target`, после загрузки
  `active (running)`, `/run/a41-upsd.state` обновляется.
* После загрузки `store_mode=1`, `status=Not charging`, `capacity=99`,
  `ups_hold=1`; в логе ядра `sec_bat_set_charge set Buck-Off mode`,
  `s2mu106_fg_periodic_read_power`: `ichgin(11mA)` — система питается от АКБ
  и разряжает её к 60 % (при 99 % это ~100–300 мА, часы; так и задумано).
* Голоса при charging: `ICC: VOTER_CABLE 3000 -> VOTER_STORE_MODE 600`,
  `FCC: VOTER_CABLE 2400 -> VOTER_UPS 500`,
  `set_charging_current: power(3000), input(600), charge(500)`;
  `CHGEN: VOTER_STORE_MODE v=0 (Buck-Off)`.
* `echo 1 > batt_charge_disable` (демон остановлен): в логе только
  `set Charging-Off mode` + `s2mu106_enable_charger_switch: turn off charger`,
  без импульса `Charging-On`; `CHGEN: VOTER_UPS v=1`;
  `s2mu106_fg_periodic_read_power`: `ichgin(368mA)` — система на VBUS, АКБ
  не заряжается. `echo 0` возвращает `Buck-Off mode` (тоже без импульса).
* Логика демона проверена на подставном sysfs: перегрев 46.0 °C → запрет,
  44.0 °C удерживает запрет, 43.0 °C снимает; холод 0.0/1.0 °C — запрет,
  2.0 °C снимает; пропадание `temp` на 3 цикла — аварийный запрет;
  `--dry-run` при 56.0 °C и при 4 % на батарее выдаёт `POWEROFF (dry-run)`.
* Температурный путь ядра использует ту же ветку `ups_block`, что и
  `batt_charge_disable` (проверено выше); искусственно поднять температуру
  на устройстве нечем — `CONFIG_ENG_BATTERY_CONCEPT` в образе выключен.

