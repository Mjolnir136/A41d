# Фаза 4 — прошивка и первый запуск

> Актуальное состояние (2026-12-14): на телефоне работает Debian 12; проверены
> Wi-Fi (`docs/06-wifi.md`), USB-хост/Ethernet и возврат к ПК
> (`docs/08-usb-host-net.md`), кнопка Power (`docs/07-power.md`).
> Стоковая прошивка и готовые `out/*.img` в репозиторий не входят.

## Предусловия (Гейт 0)

Прошивка начинается **только** когда выполнено всё из `docs/01-gate0.md`:

- [x] OEM unlocking включён; загрузчик — разблокировать (Knox сгорает навсегда);
- [x] стоковая прошивка `A415FXXS8DXE2` скачана и лежит локально (путь отката),
      `md5` AP сошёлся, `vbmeta` подтверждает `SM-A415F` + `A415FXXS8DXE2`;
- [x] заголовок стокового `boot.img` сверен с `configs/bootimg-a41.env` — все 6 полей
      совпали (дампа через mtkclient не потребовалось);
- [x] `out/boot.img` несёт DTB (99303 байта) — без него ядро не загрузится.

## Что прошиваем

| Образ | Раздел | Устройство | Размер |
|---|---|---|---|
| `out/boot.img` (ядро + initramfs) | BOOT | `/dev/mmcblk0p35` | 15 МБ (лимит 32 МБ) |
| `out/rootfs.img` (Debian ext4) | USERDATA | `/dev/mmcblk0p52` | 2 ГБ (растянется на 50 ГБ) |

**Не трогать** `mmcblk0p3` / `mmcblk0p4` — это EFS/sec_efs: IMEI и калибровка модема.
Восстановить их нельзя.

## Download Mode

Fastboot на Samsung нет. Порядок важен — кабель **последним**:

1. Выключить телефон полностью.
2. Кабель **отключён**, зажать **Vol Up + Vol Down**.
3. Не отпуская, подключить кабель.
4. На синем экране предупреждения нажать **Vol Up** — вход в download mode.

Проверка с хоста: `lsusb -d 04e8:685d` (в Download Mode это единственный ID).

### Если телефон не выключается и не входит в Download Mode

Типичный случай — прошито наше ядро, на экране бегут строки лога (`alive`
каждую секунду), и «Power ~10 с» вместо выключения даёт перезагрузку в то же
ядро. Порядок:

1. **Отключить кабель** — с подключённым телефон уходит в зарядку, кнопки
   обрабатываются иначе.
2. **Power + Vol Down 7–10 с** — принудительный сброс (экран гаснет).
3. Как только экран погас — **Vol Up + Vol Down**, затем вставить кабель,
   затем короткое **Vol Up**.
4. Если после п.2 телефон снова грузит наше ядро: держать **только Power
   20–30 с** (жёсткое отключение питания на PMIC), выждать 10 с, повторить п.3.
   Тот же приём работает как «Power + Vol Down 20 с».
5. Крайний случай — дать батарее сесть: с бегущим логом телефон греется и
   разряжается сам (часы, не сутки).

Ту же подсказку печатает `./scripts/flash-a41.sh`, если устройства нет;
`--wait` дополнительно ждёт его до 15 минут, опрашивая `lsusb` раз в секунду —
удобно, когда момент входа в Download Mode ловится руками.

## Прошивка (Heimdall)

PIT читается в **отдельной** сессии (для справки), потому что после любой команды
протокол закрывается:

```bash
# сессия 1 — только чтение (по желанию, для справки)
heimdall print-pit --no-reboot > out/logs/pit.txt
python3 scripts/pit-summary.py out/logs/pit.txt
# затем перезагрузить телефон (Power ~10 с) и снова войти в download mode

# сессия 2 — запись, одной командой
./scripts/flash-a41.sh
```

> 💡 **Сессию можно переиспользовать без отключения кабеля.** После завершения
> команды (даже неудачной, «Protocol initialisation failed») телефон остаётся в
> download mode, но его USB-протокол уже «израсходован». Достаточно дёрнуть
> порт — загрузчик заново поднимется на том же кабеле:
>
> ```bash
> DEV=$(lsusb | awk '/04e8:685d/{gsub(":","",$4); print $2"/"$4}')
> python3 -c "import os,fcntl; fd=os.open('/dev/bus/usb/$DEV',os.O_WRONLY); fcntl.ioctl(fd,0x5514)"
> ```
>
> Проверено: после `USBDEVFS_RESET` (0x5514) устройство перечисляется заново тем
> же `04e8:685d`, `heimdall detect` отвечает `Device detected` и следующая
> прошивка проходит — перезагрузка руками не нужна. Перезагрузка (Power ~10 с)
> всё равно нужна, чтобы выйти из download mode и загрузиться в Debian.

> ⚠️ **Имена разделов — в нижнем регистре.** В PIT этого устройства все имена
> записаны как `boot`, `userdata`, `dtbo`, `vbmeta` (без верхнего регистра),
> и Heimdall сверяет их строго. Привычное `heimdall flash --BOOT ...` падает с
> `ERROR: Partition "BOOT" does not exist in the specified PIT.`
> Правильно — `--boot` / `--userdata`; `./scripts/flash-a41.sh` подставляет их
> сам из `out/logs/pit.txt`.

Вручную то же самое:

```bash
heimdall flash --boot out/boot.img --userdata out/rootfs.img --no-reboot
```

По отдельности — каждая в своей сессии (перезагрузка между ними):

```bash
heimdall flash --boot out/boot.img          # только ядро/initramfs
heimdall flash --userdata out/rootfs.img
```

`./scripts/flash-a41.sh` понимает два флага: `--only-boot` (только `boot.img`) и
`--dry-run` (печатает итоговую команду, телефон не нужен — удобно проверить имена
разделов). Лог сессии пишется в `out/logs/flash.log`.

Если Heimdall отказывается писать 2 ГБ в USERDATA (бывает на медленных кабелях —
таймаут протокола), есть два обхода:

1. **mtkclient** (BROM/Preloader, `mtk w` умеет писать разделы):
   ```bash
   mtk w boot out/boot.img
   mtk w userdata out/rootfs.img
   ```
2. Уменьшить образ: `IMG_SIZE=1G ./rootfs/build.sh` — первая загрузка всё равно
   растянет ФС на весь раздел.

После успешной записи — `heimdall close-pc-screen` или просто выключить кабелем.

## Откат на Android (если не загрузилось)

Download Mode живёт в preloader/LK, которые мы не трогаем, поэтому откат всегда
возможен — из **отдельной** сессии Heimdall:

```bash
# телефон: Power ~10 с -> обе кнопки громкости + кабель -> короткое Vol Up
heimdall flash --boot out/backup/stock-boot.img --no-reboot
```

`out/backup/stock-boot.img` — стоковый `boot.img`, уже извлечённый из
`stock/AP_A415FXXS8DXE2_*.tar.md5` (33 554 432 байта, ровно размер раздела BOOT).
Если его нет — `./scripts/check-gate0.sh` достанет заново.
Андроид оживёт после перезагрузки; `USERDATA` останется нашим ext4, так что при
возврате к Android дополнительно понадобится `heimdall flash --userdata ...`
(либо `wipe` в рекавери).

## Первый запуск

1. Отключить кабель, **Power ~10 с** (выход из download mode), затем короткое Power —
   телефон грузится в наше ядро, initramfs поднимает USB-gadget.
   Оранжевое предупреждение «bootloader unlocked» на экране — норма, само уйдёт.
2. На хосте появляются:
   - `/dev/ttyACM0` — консоль (115200 8N1);
   - сетевой интерфейс (`usb0`/`enx…`/`enp0s20u1`) — адрес хосту ставит
     `./scripts/usb-net.sh` (`172.16.42.1/24`).

   В `lsusb` телефон выглядит как `1d6b:0104 Linux Foundation Multifunction
   Composite Gadget`, `iProduct = Galaxy A41 (Debian)`, 4 интерфейса
   (`2/2` + `10/0` — ACM, `224/1` + `10/0` — RNDIS). Это и есть подтверждение,
   что initramfs дошёл до `setup_gadget` и MUIC переключил COM1/COM2 в AP.
3. Консоль (нужен `dialout`; иначе `sudo`):

   ```bash
   sudo ./scripts/serial-log.sh                              # out/logs/serial.log
   sudo ./scripts/serial-log.sh /dev/ttyACM0 out/logs/boot.log
   sudo screen /dev/ttyACM0 115200                           # или интерактивно
   ./scripts/acm-probe.sh                                    # пакетный опрос телефона
   ```

   Правила udev из репозитория открывают порт без `sudo` (в нём есть строки и
   про `ttyACM[0-9]*`, и про сам гаджет `1d6b:0104`):

   ```bash
   sudo cp configs/99-a41-usb.rules /etc/udev/rules.d/
   sudo udevadm control --reload-rules && sudo udevadm trigger --subsystem-match=tty
   sudo chmod 666 /dev/ttyACM0        # для уже подключённого телефона
   ```

   `serial-log.sh` сам ждёт узел и **переоткрывает** его после переподключения:
   при перезагрузке телефона гаджет перечисляется заново (номер USB-устройства
   и узел меняются), и уже открытый `cat`/`picocom` замолкает навсегда, хотя
   телефон жив и пишет. Запускать **до** перезагрузки — тогда ловится вся
   загрузка.

   На хосте, где нет `picocom`, подойдёт `screen` (есть в Ubuntu по умолчанию);
   выход — `Ctrl-A`, затем `\`. Чтобы не писать `sudo` каждый раз:

   ```bash
   sudo usermod -aG dialout "$USER"   # + перелогиниться
   ```

   Быстрее (действует **сразу**, без перелогина) — отдать узел группе `users`
   правилом udev из репозитория:

   ```bash
   sudo cp configs/99-a41-serial.rules /etc/udev/rules.d/
   sudo udevadm control --reload-rules && sudo udevadm trigger --subsystem-match=tty
   # для уже подключённого телефона хватит одного chgrp:
   sudo chgrp users /dev/ttyACM0
   ```

   Порт занимается монопольно (`flock`): если picocom уже запущен, второй
   процесс падает с `FATAL: cannot lock /dev/ttyACM0: Resource temporarily
   unavailable`, а `fuser`/`lsof` подскажут виновника:

   ```bash
   pgrep -af 'picocom|screen /dev/ttyACM|cat /dev/ttyACM'
   sudo pkill -f 'picocom.*ttyACM0'     # либо Ctrl-A Ctrl-Q в том терминале
   ```

   Если после `kill -9` порт остался занятым (`open` отдаёт `Device or
   resource busy`, при этом ни процессов, ни `flock` в `/proc/locks` нет) —
   это остаточное состояние tty/`cdc_acm`, файл `/dev/ttyACM0` при этом на
   месте и с правами. Лечится перепривязкой драйвера на хосте (телефон не
   перезагружается):

   ```bash
   sudo ./scripts/usb-console-reset.sh            # unbind/bind cdc_acm + группа users
   sudo ./scripts/usb-console-reset.sh --reset    # если не помогло: USBDEVFS_RESET
   ```

   Одна команда в консоль с ответом в файл (удобно для разбора без интерактива):

   ```bash
   ./scripts/serial-cmd.sh 'dmesg | tail -40'     # 6 с на ответ, -> out/logs/serial-cmd.log
   ./scripts/serial-cmd.sh 'cat /proc/cmdline' 3
   ./scripts/serial-cmd.sh --lines                # держит ли кто-то ttyGS0 на телефоне
   ```

   `--lines` читает линии модема через `TIOCMGET`: `cdc_acm` поднимает `DCD`/`DSR`
   только когда на телефоне кто-то открыл `ttyGS0`. Снятые линии при живом
   `/dev/ttyACM0` = на телефоне нет ни шелла initramfs (`a41.debug`), ни getty
   из rootfs — ответа можно не ждать. Диагностический образ
   (`configs/bootimg-a41-diag.env`) содержит `a41.debug`, поэтому после его
   прошивки шелл на `ttyGS0` есть сразу, ещё до монтирования rootfs.

   Ожидаемые строки: `[a41-init] gadget подключён к UDC=…`, `rootfs смонтирован`,
   `switch_root -> /dev/mmcblk0p52`.

   **Если порт молчит, а `/dev/ttyACM0` есть** (так было на v8): гаджет
   перечислился, но `printk` в USB не уходил — в конфиге не было
   `CONFIG_U_SERIAL_CONSOLE`, и `console=ttyGS0` не регистрировал консоль вообще
   (см. `docs/02-kernel.md`, раздел v8b). Проверка, что прошит свежий образ:

   ```bash
   zcat out/Image.gz | strings | grep 'screen log v'   # → «screen log v9 active»
   lsusb | grep 0525:a4a7                              # быть НЕ должно (это legacy g_serial)
   ```

4. **Первый старт долгий.** `resize2fs` растягивает 2 ГБ до 50 ГБ — это минуты тишины,
   это нормально. Не перепрошивать, ждать.
5. Вход: `root` / `a41` (или пароль из `a41.rootpass=`), затем `passwd`.

SSH (после того как хост получил адрес в USB-сети):

```bash
ssh root@172.16.42.2
```

## Итерации без перепрошивки rootfs

Ядро меняется часто, rootfs — редко. Из работающей системы:

```bash
# на телефоне, по SSH
dd if=boot.img of=/dev/mmcblk0p35 bs=4M && reboot
```

`boot.img` предварительно скопировать на телефон (`scp`). Это трогает только BOOT.

Проблемы с сопоставлением boot ↔ root нет: cmdline использует путь
`a41.root=/dev/mmcblk0p52`, а не UUID ФС (в отличие от pmOS, где UUID зашивается
в cmdline и пары boot/root обязаны быть из одной сборки).

## Если загрузчик не принимает boot.img

Признак: device уходит в download mode/recovery вместо загрузки. Причина — AVB/dm-verity.
Тогда прошить пустой vbmeta с выключенной проверкой:

```bash
heimdall flash --VBMETA vbmeta-disabled.img
```

(`vbmeta` — `mmcblk0p31`, `vbmeta_samsung` — `mmcblk0p32`; штатные образы сохранить из дампа.)

## Откат

```bash
# стоковое состояние
heimdall flash --boot stock-boot.img
heimdall flash --userdata stock-userdata.img   # либо полный Odin-образ A415FXXS8DXE2
```

Полный откат — прошивка `A415FXXS8DXE2` через Odin (AP + CSC). Загрузчик после
разблокировки останется разблокированным, Knox — сгоревшим; это не откатывается.

## Известные грабли (проверено на A31, та же платформа)

| Грабля | Суть |
|---|---|
| Ядро обязано быть gzip | BOOT = ровно 32 МБ; несжатый `Image` ~33 МБ, `Image.gz` — 14 МБ |
| Пустой DTB в заголовке v2 | DTB живёт в `dtbo`; AOSP-`mkbootimg` такое запрещает — патч в `toolchain/mkbootimg/mkbootimg.py` |
| Долгий первый старт | `resize2fs` блокирует boot; sshd поднимается не сразу |
| Питание 24/7 | без сети по USB телефон может уходить в сон — Фаза 6 |

## Первый `switch_root`: прошивка рабочего образа

После отладки прошивается **нормальный** профиль (`configs/bootimg-a41.env`):
в cmdline нет `a41.debug`, есть `console=ttyGS0,115200 console=tty0`,
`a41.root=/dev/mmcblk0p52 a41.rootfstype=ext4`, а с v19 ещё
`loglevel=3 a41screenlog=clean` — тихая консоль и экран без отладочной графики
(сетки, рамки, полос-счётчиков и 7 строк телеметрии). Историю режимов экрана см.
`02-kernel.md`, раздел «v19».

```bash
./initramfs/build.sh                        # out/initramfs.cpio.gz
./scripts/pack-bootimg.sh                   # -> out/boot.img (без a41.debug)
BOOT_OUT=out/boot-diag.img ./scripts/pack-bootimg.sh   # отладочный, на всякий случай
./scripts/flash-a41.sh --only-boot          # BOOT_IMG по умолчанию = out/boot.img
```

| Артефакт | md5 | Что внутри |
|---|---|---|
| `out/initramfs.cpio.gz` | `c5dccc499740c75915643297c0f11d31` | `INIT_V=18`, `net_name()` с `rndis*`, `net_up()` после бинда UDC |
| `out/Image.gz` | `d7f47f98bb4eca62a406ed90323e612e` | драйвер v20 (`screen log v10`): окно лога от позиции записи, заливка на всю строку; пересобрано **без** `a41_pwrkey` |
| `out/boot.img` | `8f71eb7d83122f5959b28dbc38bb7e06` | рабочий профиль: `loglevel=3 a41screenlog=clean` (кнопка Power работает штатной цепочкой `pmic_irq`+`kpd`, см. `07-power.md`) |
| `out/boot-v19.img` | `9e53a7c2fe54c52d476a9433b9e789a2` | прошлый образ (текста на экране не было) — запасной вариант |
| `out/boot-diag.img` | `70b54a54c5dfbd07f8a2b47aab937dd9` | `a41.debug a41.screen=quiet` |

> Актуальная проверенная сборка на телефоне — `4.14.186 #55` (плюс правки
> Wi-Fi/CONSYS и `mt_power_off`; см. `docs/06-wifi.md`, `docs/07-power.md`).
> Перепрошивка `out/boot.img` не обязательна, если текущая сборка уже содержит
> нужные правки.

Как понять, что `switch_root` произошёл (по USB-консоли и по фото):

1. `[a41-init] init start: proc/sys/dev/run mounted` → `UDC=musb-hdrc (…)` →
   `gadget: acm + rndis linked` → `net: rndis0 up (inet 172.16.42.2/24 …)`;
2. `[a41-init] looking for rootfs on /dev/mmcblk0p52` →
   `[a41-init] rootfs mounted: /dev/mmcblk0p52 -> /newroot` →
   `[a41-init] switch_root -> /dev/mmcblk0p52` — на этом вывод initramfs
   заканчивается, на экране остаётся маркер `S=22`;
3. через несколько секунд начинается systemd (`systemd 252 running in system
   mode`), `resize2fs` из `a41-firstboot.sh` может занять десятки секунд;
4. появляется `a41 login:` на `ttyGS0` (вход `root`, пароль из `a41.rootpass=`
   или `a41`) и `getty@tty1` на экране.

> ✅ **Проверено (v18, 12.12):** `out/boot.img` (`3fc4d7cc…`) прошит через
> `BOOT_IMG=out/boot.img ./scripts/flash-a41.sh --only-boot`, heimdall отчитался
> `boot upload successful`; после выключения/включения телефон загрузился в
> Debian. Цепочку видно в `dmesg` уже с самого телефона (хостовый логгер
> подключается к порту только на ~26 с, поэтому строки initramfs 2–24 с в нём
> теряются — это нормально, `dmesg` хранит всё):
>
> ```
> [a41-init] dev nodes: kmsg=yes console=yes fb0=yes root=devtmpfs
> [a41-init] gadget: acm.gs0 + rndis linked into c.1
> [a41-init] looking for rootfs on /dev/mmcblk0p52
> [a41-init] rootfs mounted: /dev/mmcblk0p52 -> /newroot
> ...
> Debian GNU/Linux 12 a41 ttyGS0
> a41 login:
> ```
>
> `--no-reboot` оставляет телефон в Download Mode: кабель отключить, `Power`
> ~10 с (выключить), затем включить — образ уже в `boot`, ничего прошивать не
> нужно. После `switch_root` консоль нужно открыть **один раз и не закрывать**
> (`scripts/acm-console.py`), иначе `getty` умрёт по SIGHUP — см.
> `03-initramfs.md`, «Порт консоли нельзя закрывать».

Если вместо этого видно `rootfs not found on … - searching /etc/a41-rootfs
marker` и затем `ERROR: rootfs not found. Debug shell.` — init печатает список
просмотренных разделов и уходит в `idle_forever` с шеллом на `ttyGS0` (т.е.
даже без отладочного образа консоль остаётся).

### Прошито v20: экран показывает лог — проверено по кадру, без фотоаппарата

Прошивка: `heimdall flash --boot out/boot.img` (без `--no-reboot`, телефон
перезагрузился сам) → `boot upload successful`, `Rebooting device...`,
`heimdall rc=0`.

Проверка шла по USB-консоли (`scripts/acm-push.sh` + `scripts/fb-*.pl`),
телефон при этом уже в Debian, `uname -r` → `4.14.186`:

| Проверка | Результат |
|---|---|
| `dmesg \| grep alive` | `a41_screenlog: alive … pk=643` → драйвер жив и считает кадры |
| `scripts/fb-stat.pl` (до теста kmsg) | каждый из 3 буферов: `nz=125672 box x=0..1069 y=4..1015`, **только `0xffffff`** — серого `0x808080` у правого края больше нет |
| `scripts/fb-ocr.pl` (OCR по `font_vga_8x16`) | экран читается как текст: `[ 0.141567] (0)[1:swapper/0]sec_debug_init_extra_info: magic: 1`, `[ 2.162974] (1)[1:init][a41-init] dev nodes: kmsg=yes console=yes fb0=yes root=devtmpfs` … — строки идут **сверху**, перенос на 67-м символе |
| прокрутка | 50×`echo "<1>SCROLLTEST line N of 50" > /dev/kmsg` → окно сдвинулось, последняя строка прижата к низу (`y` заполнен до `2359`), `line 50 of 50` — в предпоследней строке экрана |
| правый край после прокрутки | `box x=0..1069` — за границей 1069 ни одного пикселя (раньше там жила полоса загрузчика) |
| контрольная перезагрузка (`reboot` из Debian) | после холодной загрузки OCR снова читает лог **с первой строки**: `[ 0.141582] (0)[1:swapper/0]sec_debug_init_extra_info: magic: 1` … `[ 2.292552] (3)[1:init][a41-init] rootfs mounted: /dev/mmcblk0p52 -> /newroot`; `fb-stat.pl` → `nz=125940 box x=0..1069 y=4..1015`, только `0xffffff` |

### Прошито v19: полный образ (boot + userdata), проверено на телефоне

Прошивка шла одной сессией Heimdall: `boot`, затем `userdata` (2 ГБ, ~4 мин).

```
Uploading boot … boot upload successful
Uploading userdata … userdata upload successful
OK: записано. Телефон остался в Download Mode (--no-reboot).
```

После `Power ~10 с` телефон загрузился сам, без единой правки руками:

| Проверка | Результат |
|---|---|
| `uname -r` | `4.14.186 #45 SMP PREEMPT Sat Dec 12 16:45:18 UTC 2026` — новое ядро (v19) |
| `/proc/cmdline` | `… loglevel=3 panic=0 a41screenlog=clean a41.net=rndis a41.root=/dev/mmcblk0p52 …` |
| `df -h /` | `/dev/mmcblk0p52 51G 1.1G 47G 3% /` (firstboot растянул образ) |
| `ip -4 a show rndis0` | `172.16.42.2/24` **без ручных команд** — фикс оверлея теперь в образе |
| `/dev/input/` | `event0 … event6` (тач `bt532`/`sec_touchscreen` на месте) |
| `systemctl is-active ssh systemd-networkd serial-getty@ttyGS0` | `active active active`, `systemctl --failed` → 0 |
| консоль | `loglevel=3`: вендорского спама (`[GAMMA]`, `mt635x-auxadc`, `SHUB`, `MPU`) **нет**, только init/маркеры и диалог логина |
| экран | без сетки, рамки, полос и 7 строк телеметрии — только текст лога |

Порядок входа в Download Mode без кнопок почти не отличается, но есть нюанс:
`poweroff` из Debian по консоли (`printf 'poweroff\r' > /tmp/a41-acm-in`) гасит
телефон чисто, после чего достаточно **Vol Up + Vol Down + кабель** и короткого
`Vol Up` на синем экране. `boot upload successful` печатается до `userdata`,
поэтому по логу видно, что именно легло.

> Строки `a41_screenlog: screen log v9 active (… static=0 plain=1 nostatus=1)`
> в `dmesg` после загрузки нет — её вымыло из кольцевого буфера ранним
> вендорским спамом (самая старая запись в `dmesg` — уже `t=1.85 s`, а
> `console_initcall` драйвера выполняется раньше). Режим проверяется по
> `/proc/cmdline` и глазами по экрану; heartbeat `a41_screenlog: alive` в логе
> подтверждает, что драйвер жив.



Отладочный образ собирается так (профиль подключается сам по имени файла):

```bash
./initramfs/build.sh                                        # out/initramfs.cpio.gz
BOOT_OUT=out/boot-diag.img ./scripts/pack-bootimg.sh        # cmdline: … a41.debug
./scripts/inspect-bootimg.py out/boot-diag.img              # проверить cmdline и md5
```

`scripts/flash-a41.sh` берёт образ из `$BOOT_IMG` (по умолчанию `out/boot.img`),
поэтому отладочный образ прошивается без перезаписи рабочего:

```bash
BOOT_IMG=out/boot-diag.img ./scripts/flash-a41.sh --only-boot
```

> ⚠️ `pack-bootimg.sh` первым делом перечитывает `configs/bootimg-a41.env`,
> поэтому «`source configs/bootimg-a41-diag.env` + запуск скрипта» даёт образ со
> **стоковым** cmdline: без `a41.debug` initramfs уходит в `switch_root`, и
> отладочного шелла/отчёта не будет вовсе. Передавайте профиль через `BOOT_ENV`
> или просто называйте выходной файл `*diag*` (скрипт подхватит профиль сам и
> упадёт с ошибкой, если в cmdline нет `a41.debug`).

Тот же запуск, но с ожиданием Download Mode (удобно, когда телефон в бутлупе —
не нужно ловить момент вручную): скрипт опрашивает `lsusb -d 04e8:685d` и
прошивает, как только устройство появилось:

```bash
while ! lsusb -d 04e8:685d >/dev/null; do sleep 2; done
heimdall flash --boot out/boot-diag.img      # без --no-reboot: сам перезагрузится
```

## Паника на MTK-ядре Samsung перезагружает телефон

`CONFIG_MTK_AEE_IPANIC=y` + `CONFIG_SEC_DEBUG=y`: паника не зависает (даже с
`panic=0`), а пишется в раздел **`expdb`** (pit_id 8, 20 МиБ) и SoC сбрасывается.
Поэтому «сам ребутится» ≠ «не паника», а `expdb` — единственное место, где
панический лог переживает перезагрузку (штатного способа скачать раздел
у heimdall 2.1.0 в Ubuntu нет: экшена `dump` в сборке отсутствует).
