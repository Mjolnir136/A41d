# Фаза 1 — сборка ядра 4.14.186 для a41

## Источник

| Параметр | Значение |
|---|---|
| Репозиторий | `https://github.com/Galaxy-MT6768/android_kernel_samsung_mt6768` |
| Ветка | `lineage-19.1` |
| Коммит | `48d7bfb222e1e722b9c77f78beef056d0011f4cc` |
| Версия | Linux 4.14.186 (downstream Samsung/MTK) |
| База конфига | `arch/arm64/configs/a41_defconfig` (родной для A41) |

Почему LineageOS-дерево, а не стоковое Samsung: в нём **уже отключены Samsung RKP
(`CONFIG_UH`) и DEFEX** — две подсистемы, которые на стоковом дереве активно мешают
загружать не-Android userspace. Это снимает многодневную возню.

`secure/` и проверки подписи модулей не мешают: `MODULE_SIG_FORCE` не выставлен.

## Что добавлено поверх `a41_defconfig`

Смотри `configs/a41-fragment.config` — там же комментарии «зачем». Кратко:

| Группа | Опции | Зачем |
|---|---|---|
| `/dev` | `DEVTMPFS`, `DEVTMPFS_MOUNT` | без них в initramfs нет `/dev` — Android заполнял его иначе |
| Консоль | `VT`, `VT_CONSOLE`, `FRAMEBUFFER_CONSOLE` | отладка на экране (для headless не обязательна) |
| ФС | `NETWORK_FILESYSTEMS`, `NFS_FS`, `NFS_V4`, `NFSD`, `CIFS`, `SQUASHFS` | сетевое хранилище, btrfs-подобные образы |
| namespaces | `USER_NS`, `IPC_NS`, `UTS_NS`, `PID_NS`, `NET_NS` | Docker, systemd |
| cgroups | `CGROUP_DEVICE`, `CGROUP_PIDS`, `BLK_CGROUP`, `CFS_BANDWIDTH`, `CGROUP_NET_PRIO` | лимиты для контейнеров |
| сеть | `NF_TABLES`, `VETH`, `BRIDGE_NETFILTER`, `MACVLAN`, `IPVLAN`, `VXLAN`, `IP_VS` | docker-proxy, overlay-сети |
| USB | `USB_CONFIGFS_ACM/ECM/NCM/RNDIS` | консоль `ttyGS0` + сеть по USB |
| прочее | `SECCOMP_FILTER`, `KEYS`, `POSIX_MQUEUE` | требования Docker/systemd |
| off | `IKHEADERS`, `COMPAT_VDSO` | ломают сборку 4.14 (см. A31 `docs/kernel.md`) |

**Важная находка:** в дереве выключен `CONFIG_NETWORK_FILESYSTEMS` — пока он снят,
kconfig вообще не показывает NFS/CIFS (символы невидимы), и они молча не включаются.

## Фиксы сборки (`scripts/apply-a31-fixes.sh`)

| # | Что | Почему |
|---|---|---|
| 1 | `compiler-gcc.h`: убран `always_inline` из макроса `inline` | GCC 11 иначе падает «inlining failed in call to always_inline» |
| 2 | `scripts/Makefile.lib`: `dtc_overlay` → `$(DTC)` | Samsung-овский prebuilt — x86-64 ELF, не переносимый |
| 3 | `wmt_ic_soc.c`: `DEFAULT_PATCH_FRAG_SIZE` 1000 → 256 | иначе connsys-прошивка не догружается и **нет Wi-Fi** |
| 4 | `ist40xx_sec.c`: VLA `buff[msg_len]` → `buff[128]` | современный GCC запрещает VLA с инициализатором |
| 5 | `helio-dvfsrc-ipi.c`: `<...>` → `"..."` | локальный заголовок не находился |
| 6 | 87 Makefile: `-Werror` → `-Wno-error` | MTK форсирует `-Werror`, GCC 11 строже (format, duplicate-const…) |
| 7 | `drivers/devfreq/Makefile`: `-I$(srctree)/drivers/devfreq` | нужно подкаталогам v1/v2 (v3/v4 это уже делают) |
| 8 | `configs/extra-includes.txt` (авто) | `scripts/auto-fix-includes.sh` находит «дырки» Android-сборки |

Плюс `-fgnu89-inline` в `KCFLAGS`: код 4.14 рассчитывает на семантику inline GNU89.

Отдельная правка ядра для корректного выключения: `mt_power_off()` в
`drivers/mfd/mt6358-misc.c` снимает `RG_PWRHOLD` без TMA-последовательности
(см. `docs/07-power.md`).

Патч A41 UPS (`configs/a41-ups-kernel.patch`, применяется идемпотентно
`scripts/apply-a41-ups-kernel.sh`): `sec_battery` — окно SOC 50..60 %,
float `CHARGING_OFF`, лимиты входа/fcc, температурный стоп 45 °C и
атрибут `batt_charge_disable`; `CONFIG_STORE_MODE=y` в
`configs/a41-fragment.config` (см. `docs/07-power.md`).

## Экранный лог ядра: `drivers/misc/a41_screenlog.c`

**Проблема.** На A41 fbcon рисует логотип («пингвины»), но текст `printk` на
экран не попадает, а USB-консоль (`ttyGS0`) не поднимается, потому что userspace
не стартует. Устройство слепо зависает и перезагружается (IPANIC), причину узнать
неоткуда — нет ни экрана, ни USB, ни доступа к `expdb` (в heimdall нет чтения
разделов, только `print`/`flash`).

**Решение.** Собственная консоль ядра, которая рисует приходящий текст напрямую
в `info->screen_base` шрифтом VGA 8x16 (`CONFIG_FONT_8x16`), минуя fbcon, VT и
`cfb_*`. Файл включён в сборку безусловно (`obj-y` в `drivers/misc/Makefile`),
Kconfig-опции не нужны.

| Что делает | Как |
|---|---|
| Принимает лог | `struct console` с `CON_PRINTBUFFER`, регистрируется в `console_initcall` → получает и ранние сообщения |
| Рисует | workqueue раз в 0.5 с: кадр целиком в **неотображаемый** буфер, показ — `fb_pan_display` (page flip) |
| Цвет | берётся из `fb_var` (`red/green/blue` offset+length) — на MT6768 это `RGBX8888` (`red.offset=0`, `blue.offset=16`) |
| Ловит панику | `panic_notifier_list` → полная перерисовка в момент паники (успевает до сброса SoC) |
| Показывает, что живой | раз в секунду печатает `a41_screenlog: alive <uptime> rx=<байт> pk=<кадров>` |
| Отключается | cmdline-параметр `a41nscreenlog` |

Что видно на экране:

- три строки диагностики сверху:
  - `v8 <x>x<y> <bpp>bpp ll=<line_length> vo=<xres_virtual>x<yres_virtual>`
    `b=<рисуемый кадр>/<всего кадров> t=<uptime>s`;
  - `r<off>/<len> g<...> b<...> sc=<масштаб глифа> <cols>x<rows>`
    (размер текста) `rx=<байт принято от printk>`;
  - `pk=<успешных page flip> e=<код возврата pan_display> p=<длительность
    pan_display, мс> fl=<page flip включён> nf=<отказов подряд>`;
- поток лога ядра (с `initcall_debug` — построчно, какой initcall выполняется);
- сетка каждые 100 px и рамка по краю в цвете **подписи кадра**: буфер 0 —
  жёлтый, буфер 1 — голубой, буфер 2 — пурпурный. По одной фотографии видно,
  какой именно кадр сейчас на панели, а рваный кадр выдаёт себя тем, что на нём
  видны два цвета сразу;
- четыре угловых квадрата (R/G/B/W) — совпал цвет, значит формат пикселя верный;
- бегунок внизу — сдвигается на шаг за тик, значит workqueue жива;
- последняя строка `alive N.NNs` — если она замерла на каком-то числе секунд,
  а `t=` при этом растёт, значит встал только `printk` (например, на
  `console_lock`), а не ядро;
- при панике — полный текст паники с oops/backtrace, он остаётся на экране,
  пока IPANIC пишет дамп в `expdb` и перезагружает SoC.

**Почему page flip.** Раньше кадр рисовался в тот же буфер, который в этот момент
сканировался, и «пушился» `pan_display` с `yoffset=0`. На command-mode панели это
даёт рваную сборку кадра из кусков разных моментов: на фото лог выглядел
столбцами и обрывками. MT6768 резервирует `DISP_GetPages() = 3` кадра
(`yres_virtual = 3 * yres`), поэтому драйвер рисует в свободный кадр и
показывает его целиком через `fb_pan_display(yoffset = buf * yres)` — так же,
как это делает SurfaceFlinger. Если панорамирование не примут (`e != 0`),
драйвер сам возвращается к одному буферу.

**Что показал v5 и что изменено в v6.** На v5 лог на экране появляется, но кадры
чередуются «нормальный / рваный». То есть flip до панели доходит, но панель
иногда читает буфер, в который идёт запись, либо адрес слоя защёлкивается на
кадр позже. В v6:

- рисование идёт во все три кадра по кругу (`b=0/3 → 1/3 → 2/3`), а не в два:
  запись всегда попадает в кадр, который был на панели два пуша назад;
- `wmb()` в конце отрисовки — кадр сразу становится источником DMA для OVL,
  и без барьера часть строк могла ещё лежать в буфере записи CPU;
- `pan_display` не вызывается до регистрации `fb0` (её ловит
  `fb_register_client`): `mtkfb_probe()` вызывает `primary_display_init()`
  раньше `register_framebuffer()`, так что к моменту события путь дисплея уже
  построен; вызов же до неё разыменовывает `dpmgr` без проверок — вероятная
  причина «сразу уходит в ребут»;
- `p=` показывает длительность `pan_display`: MTK внутри ждёт `frame done`
  панели, поэтому успешный flip занимает миллисекунды, а `p=0` означает
  асинхронный триггер.

Как читать статус: `t=` растёт — ядро живо; `rx=` растёт — printk доходит до
консоли; `pk=` растёт при `e=0` — flip'ы принимаются; `b=` меняется
`0→1→2` — крутятся все кадры; цвет сетки/рамки совпадает с `b=` — панель
показывает именно тот кадр, который мы только что нарисовали.

**v7 (диагностика «битого кадра»).** Наблюдение с устройства: из трёх кадров
портится ровно один (сетка с зелёным каналом), остальные целые. Значит дело не
в тайминге, а в конкретном адресе кадра. В v7 добавлено:

- **полосы-счётчик** в левом верхнем углу: 1, 2 или 3 белые полосы = номер
  кадра. Число полос видно на фото, даже если цвета искажены;
- **`chg=<n>/12`** — сторож кадра: 12 точек подписи (рамка, сетка, углы,
  полосы) запоминаются сразу после отрисовки и перечитываются на следующем
  тике. `chg > 0` означает, что в наш кадровый буфер пишет **кто-то ещё**
  (DAL, слой шрифта из LK, fbcon) — тогда «полоски» не наша вина;
- **`sm=<hex>` `off=<hex>`** — физический адрес базы fb (`fix.smem_start`) и
  смещение рисуемого кадра. Важно, потому что OVL получает адрес физическим
  (`mtk_ovl.c: dst->addr = src->src_phy_addr`), а `disp_hal_allocate_framebuffer()`
  дополнительно обрезает MVA до 32 бит (`*mva = pa_start & 0xffffffff`);
- `p=` — длительность `pan_display` в мс (MTK внутри ждёт frame done панели);
- cmdline **`a41screenlog=static`** — рисовать и показывать только кадр 0, без
  переключения. Изоляция: чисто в static → виноват page flip; полосы есть и в
  static → OVL/DSI читает память кадра не так, как мы пишем.

Учтено при разборе: MTK резервирует **последний** кадр под dim-слой
(`get_dim_layer_mva_addr()` = `framebuffer_mva + (pages-1)*frame_size`), а
`DISP_GetFBRamSize()` считается по тем же `ALIGN_TO(xres,32)×ALIGN_TO(yres,32)`,
что и `MTK_FB_SIZEV`, поэтому DAL начинается ровно за тремя нашими кадрами.

**v8 (найдена причина «битого кадра»: fbcon).** Фотографии экрана с устройства
(все кадры подряд) показали: целы кадры 1 и 2 (циан/пурпур),
изодран всегда кадр 0 (жёлтый). На нём — чёрный фон и обрывки глифов высотой
~10 px, то есть **шрифт fbcon 8x16**, а не наш 16x32. Причина в самом ядре:

- `fbcon_fb_registered()` (`drivers/video/fbdev/core/fbcon.c`) сравнивает
  `con2fb_map_boot[i]` (по умолчанию нули) с `info->node` первого
  зарегистрированного fb и вызывает `do_fbcon_takeover()`. Это происходит
  **независимо от `console=` в cmdline** — поэтому убранный когда-то `tty0`
  ничего не дал, а `fbcon=nodefer` в диагностическом профиле только ускорял
  захват;
- после захвата fbcon рисует по адресу **базы** fb (`vc_origin =
  info->screen_buffer`), а не по `yoffset`. База у MTK — это кадр 0 нашей
  тройной буферизации. Отсюда ровно то, что видно на фото: fbcon затирает
  только кадр 0 своим чёрным фоном, кадры 1 и 2 не трогает и они целые.

Поэтому в `configs/a41-fragment.config` **выключены** `CONFIG_FRAMEBUFFER_CONSOLE`
и `CONFIG_LOGO` (logo рисует тот же fbcon, `fbcon_prepare_logo`). Экран
принадлежит только `a41_screenlog`; оболочка initramfs живёт на `/dev/ttyGS0`,
VT ей не нужен, поэтому `CONFIG_VT`/`CONFIG_VT_CONSOLE` оставлены как есть.
Проверка образа: `strings` по распакованному `Image` не должен содержать
`fbcon_*`/`switching to colour frame buffer`.

Дополнительно в v8 (чтобы больше не разбирать фотоснимки):

- **крупный индикатор 160x160** внизу по центру: зелёный — в наш кадр никто
  посторонний не писал и flip'ы идут; красный — `chg>0`, есть второй писатель;
  синий — `pan_display` отказывает или драйвер уже свалился на один кадр;
- **`pr_info("stat b=%u/%u off=%lx sm=%lx chg=%u e=%d p=%lums nf=%d")`** раз
  в 10 c — те же числа, что на экране, но текстом: читаются из dmesg/`ttyGS0`,
  а не с фотографии.

**v8b (почему `ttyACM0` молчал, хотя гаджет есть).** После прошивки v8 телефон
перечислился на хосте (`lsusb` → `0525:a4a7` «Gadget Serial v2.4»,
`Mfr=Linux 4.14.186 with musb-hdrc`, в хостовом dmesg — `cdc_acm … ttyACM0`),
но в порту была **полная тишина**, при этом экран продолжал «писать». Обе
причины — в конфиге ядра:

1. **`console=ttyGS0,115200` не регистрирует ничего.** Код USB-консоли в
   `drivers/usb/gadget/function/u_serial.c` (`struct console gserial_cons`,
   `.name = "ttyGS"`, `.flags = CON_PRINTBUFFER`) целиком лежит под
   `#ifdef CONFIG_U_SERIAL_CONSOLE` (строки 1099–1338), а `register_console()`
   вызывается из `gserial_alloc_line()`. В нашем конфиге символ был снят
   (`# CONFIG_U_SERIAL_CONSOLE is not set`), поэтому printk в USB не уходил
   вообще — единственной консолью был `a41_screenlog` (экран). Лечение:
   `CONFIG_U_SERIAL_CONSOLE=y` (`drivers/usb/gadget/Kconfig`, зависит от
   `USB_U_SERIAL`).
2. **legacy `g_serial` занимал UDC раньше initramfs.** `CONFIG_USB_G_SERIAL=y`
   собран в ядро и на своей инициализации вызывает `usb_composite_probe()`
   (`drivers/usb/gadget/legacy/serial.c:272`), привязываясь к единственному UDC.
   Наш configfs-гаджет из initramfs (`1d6b:0104`, «Galaxy A41 (Debian)»,
   `acm+rndis`) при этом не может занять UDC (`echo $udc > UDC` → `EBUSY`),
   поэтому **USB-сеть (`a41.net=rndis`) не поднимается никогда**: на хосте
   виден только сам g_serial (`GS_VENDOR_ID`/`GS_CDC_PRODUCT_ID 0xa4a7`).
   Лечение: `# CONFIG_USB_G_SERIAL is not set` — консоль не теряется, её
   регистрирует `u_serial` при биндинге `f_acm` (см. п.1), а «Gadget Serial
   v2.4» в `strings Image` теперь отсутствует.

Проверка образа:

```bash
zcat out/Image.gz | strings | grep -c 'Gadget Serial v2.4'   # должно быть 0
zcat out/Image.gz | strings | grep 'is not support console'  # есть → U_SERIAL_CONSOLE=y
```

Ограничения: рисуется только ASCII 0x20–0x7e.

**v9 (проверка, что на телефоне именно этот образ).** Код отрисовки не менялся:
поднята только строка версии, поэтому в логе видно `screen log v9 active`, а
статусная строка начинается с `v9`. Артефакты:

| Артефакт | md5 | Что внутри |
|---|---|---|
| `out/Image.gz` | `2fc4fbcaab363f0879ae55436a1529a0` | v9, `U_SERIAL_CONSOLE=y`, без `Gadget Serial v2.4` |
| `out/initramfs.cpio.gz` | `08fc7b3c8c934c34ad536119123717cc` | шелл на `ttyGS0` с перезапуском |
| `out/boot-diag.img` | `bdb7b3a560a8d0daeeb961a669308a44` | v9 + `… a41.debug` в cmdline |

`a41.debug` в диагностическом профиле (`configs/bootimg-a41-diag.env`) добавлен
специально: без него initramfs уходит в `switch_root`, шелла на `ttyGS0` нет, и
порт молчит даже при живом гэджете (проверено на v8: `serial-cmd.sh --lines`
показывает снятые `DCD`/`DSR` — на телефоне `ttyGS0` никто не открыл).

Проверка образа без телефона:

```bash
./scripts/inspect-bootimg.py out/boot-diag.img   # md5 ядра/ramdisk + cmdline
```

**v10 (чистый экран для фотосъёмки).** На v9 телефон загрузился, лог на экране
шёл, но **USB не перечислялся вообще** (на хосте ни одного устройства), поэтому
читать загрузку можно было только глазами по экрану — а сетка, рамка, полосы и
160×160 индикатор перекрывали строки, снимать было бесполезно. Что сделано:

- cmdline **`a41screenlog=text`** (или `=plain`): только текст белым по чёрному —
  без сетки, рамки, полос-счётчика и большого индикатора, фон чёрный вместо
  серого `SL_SHADE`. Сторож кадра (`chg`) в этом режиме отключён: пробы берутся
  в угловых маркерах, которых в чистом режиме нет, и по тексту они давали бы
  ложные срабатывания;
- статусные строки остаются текстом и в отчёте видно `v9p` — по `t=` понятно,
  растёт ли uptime (система жива) или отсчёт начался заново (перезагрузка);
- `scripts/inspect-bootimg.py` теперь печатает выбранный режим экрана.

Артефакты v10:

| Артефакт | md5 | Что внутри |
|---|---|---|
| `out/Image.gz` | `8432ab81f4dd2a844838584c81e572fe` | v10, `a41screenlog=text` |
| `out/initramfs.cpio.gz` | `3e961a5b2d86367dd677062f493eb710` | ожидание UDC (до 20 с) + внятные ошибки гаджета |
| `out/boot-diag.img` | `cfc23c70d24ddb5bc72c03d959d075bf` | v10 + `a41screenlog=text a41.debug` |

> ⚠️ Почему на v10 USB всё ещё не появился: `musb_start()` в логе экрана
> отработал на ~13.8 с (`[MUSB]mt_usb_enable 473: end`, `musb_start 1403: set
> ignore babble`), то есть UDC нашёлся и гаджет привязался — но на хосте не
> было ни одной попытки энумерации. На фото экрана при этом видно
> `Status(Charging), level(100%)`: VBUS от ПК до зарядника доходит, значит
> кабель и порт в порядке, а D+/D- до PHY AP не доходят — их переключает
> MUIC S2MU106 (`/sys/class/sec/switch/*`), который в Download Mode ставит
> загрузчик. Отсюда `usb_doctor` в initramfs v11.

**v11 (диагностика USB: MUIC + pull-up).** Ядро не менялось (оно же, что v10).
Что добавлено в initramfs:

- `usb_report` — четыре короткие строки состояния (раз в 20 с и по требованию):
  `usb: udc/bound/ttyGS0/net=[…]/link`, `muic: state/attached/adc/vbus`,
  `psu: online-состояния power_supply + батарея`, `cable: usb_cable_connected()`.
  Экран показывает только хвост лога, а сообщения гаджета уходят вверх за
  секунды — теперь состояние всегда в кадре;
- `usb_doctor` — два шага по одной гипотезе с паузой 15 с между ними:
  1. перепривязка UDC (`echo '' > UDC; echo $udc > UDC`): `musb_pullup()` пишет
     `MUSB_POWER_SOFTCONN` только при `musb->power != 0`, иначе D+ не поднят;
  2. `echo 1 > /sys/class/sec/switch/usb_en` — `muic_core_handle_attach
     (ATTACHED_DEV_USB_MUIC)`, то есть принудительный перевод COM1/COM2 в USB.

Артефакты v11:

| Артефакт | md5 | Что внутри |
|---|---|---|
| `out/Image.gz` | `8432ab81f4dd2a844838584c81e572fe` | v10, `a41screenlog=text` (без изменений) |
| `out/initramfs.cpio.gz` | `78a75368c4fc8e9d2c61760396b2f64b` | отчёт `usb_report` + `usb_doctor` (ребинд UDC, MUIC `usb_en`) |
| `out/boot-diag.img` | `e703217c1329bd625eadd9e8218e6825` | v11 + `a41screenlog=text a41.debug` |

**v12 (отчёт, который видно на экране).** Ядро не менялось (то же, что v10/v11).

Почему понадобилось: на 10 фотографиях v11 не нашлось **ни одной** строки
`[a41-init]` — только `a41_screenlog: alive`. Ядерный спам
(`s2mu106_fg_test_read` уровня `pr_info`, `[name:spm&]Power/swap` через
`printk_deferred` без префикса = уровень 4, `[GAMMA]`/`GAMMA_ERR` = `pr_notice`)
идёт десятками строк в секунду, а cmdline несёт `ignore_loglevel loglevel=8`,
из-за чего `console_loglevel` не действует. Отчёт из 5 строк уезжает из кадра
раньше, чем успевает попасть на фотографию.

Что добавлено в initramfs:

- `quiet_screen()` (перед `usb_doctor`): `ignore_loglevel=0` через
  `/sys/module/printk/parameters/ignore_loglevel` (объявлен как `module_param`,
  так что снимается на ходу), `printk = 4 4 1 7` и 80 пустых строк уровня 3 —
  вытолкнуть накопленное. После этого в кадр проходят только сообщения уровня
  `<= 3`; ведро спама v11 — уровни 4..6 и в кадр больше не попадает;
- `msg()` пишет в `/dev/kmsg` с префиксом `<3>` (KERN_ERR) — единственный
  уровень, который остаётся видимым при `console_loglevel=4`;
- пятая строка отчёта — `net: carrier=1` (`/sys/class/net/<netdev>/carrier`,
  на этом ядре `<netdev>` = `rndis0`):
  `f_rndis` вызывает `gether_connect()` на хостовом `set_alt(1)`, поэтому
  `carrier=1` доказывает энумерацию **без хоста**.

Артефакты v12:

| Артефакт | md5 | Что внутри |
|---|---|---|
| `out/Image.gz` | `8432ab81f4dd2a844838584c81e572fe` | v10 (без изменений) |
| `out/initramfs.cpio.gz` | `32d3c087aaf73a5c2106457cc4710bf0` | `quiet_screen` + `net: carrier` + `msg` уровня 3 |
| `out/boot-diag.img` | `33477a962d086108cc1f42cd2c6524e3` | v12 + `a41screenlog=text a41.debug` |

> ⚠️ Ловушка сборки: `pack-bootimg.sh` подключает диагностический профиль
> только по `BOOT_ENV=configs/bootimg-a41-diag.env` и **перечитывает**
> `configs/bootimg-a41.env` в начале, поэтому «source diag-профиля + запуск
> скрипта» даёт образ со стоковым cmdline — без `a41.debug`. Такой образ
> монтирует rootfs и уходит в `switch_root`: ни шелла, ни `usb_doctor`, ни
> отчёта. Теперь скрипт сам подключает diag-профиль, если `BOOT_OUT` содержит
> `diag`, и падает с ошибкой, если в `BOOT_CMDLINE` нет `a41.debug`.

**v13 (тишина статически + неблокирующий бинд UDC).** Ядро не менялось.

Что показала фотография v12 (t≈130..141 c): `a41_screenlog: alive`
печатается — а это `pr_info`, уровень 6,
то есть `console_loglevel` так и не был понижен; и **ни одного** блока
`[a41-init]`, хотя `status_report` печатает его каждые 20 с. Оба факта
объясняет одна причина: init не дошёл до кода после `setup_gadget` — он завис
на бинде (`echo $udc > …/UDC` → `usb_gadget_probe_driver()` → `musb_start()`
может встать в непрерываемый сон). `quiet_screen` и `status_report` в v12
стояли **после** `setup_gadget`, поэтому не выполнились ни разу.

Изменения (только cmdline и initramfs, ядро то же):

- diag-cmdline: `ignore_loglevel loglevel=8` → **`loglevel=4` без
  `ignore_loglevel`**. Фильтр действует с первого printk и не зависит от того,
  докуда дошёл init; уровни 4..7 (`Power/swap`, `GAMMA`, `MPU`, `alive`,
  `initcall_debug`) на экран больше не проходят, `<3>[a41-init]` — проходят;
- `quiet_screen()` вызывается **до** `setup_gadget` (и только при `a41.debug`;
  повторный вызов — no-op через `QUIET_DONE`);
- `udc_write()` — запись в `UDC` в фоновой подоболочке с опросом: если ядро
  зависло в bind/unbind, init печатает `ТАЙМАУТ: … ядро застряло в bind/unbind`
  и продолжает работу (проверено на FIFO без читателя под `dash` и `busybox sh`);
- стадийные маркеры в `setup_gadget` (`gadget: configfs готов…`, `…функции …`,
  `…жду /sys/class/udc…`, `UDC=… биндю гаджет`) и `status_report` **до**
  `usb_doctor`, чтобы отчёт печатался даже при зависшем шаге доктора.

Артефакты v13:

| Артефакт | md5 | Что внутри |
|---|---|---|
| `out/Image.gz` | `8432ab81f4dd2a844838584c81e572fe` | v10 (без изменений) |
| `out/initramfs.cpio.gz` | `aa332608f2b198a13798033bf1f39292` | `udc_write` + `quiet_screen` до гаджета + стадии |
| `out/boot-diag.img` | `3d96adbd0c231f073aa6ae88a0463917` | cmdline `loglevel=4` + `a41.debug` |

> После упаковки v13 в `initramfs/init` поправлены только формулировки
> комментариев (код побайтово тот же — проверено сравнением без строк,
> начинающихся с `#`), поэтому `md5` файла-источника и `init` внутри
> `out/initramfs.cpio.gz` расходятся, а сам образ соответствует таблице.

**v14 (ASCII-сообщения + `loglevel=3`).** Ядро не менялось.

Фотография v13 (uptime 199..201 c,
то есть загрузка ≈14:46 — уже прошитый v13) подтвердила, что статический фильтр
работает: `alive`, `[GAMMA]`, `[MPU]`, `Power/swap` с экрана ушли. Но остались две
проблемы:

1. **Экран всё ещё забит** — теперь строками `KERN_ERR`: `s2mu106_test_read:
   0x0a:0xfb, 0x0b:0xff, …` (дамп 45 регистров), `sec_bat_monitor_work: Fail to
   s2mu106-fuelgauge get POWER_SUPPLY_EXT_PROP_MONITOR_WORK (-22)`,
   `s2mu106_get_rawsoc`. Все они уровня 3 и проходят `loglevel=4`;
   `s2mu106_test_read()` в `s2mu106_charger.c` — это `pr_err()` (строка 95), и её
   дёргает `POWER_SUPPLY_EXT_PROP_MONITOR_WORK` (строка 1082) из
   `sec_bat_monitor_work`, то есть раз в цикл монитора. Кадр перекрывается за
   ~2.6 с (по таймстампам dmesg видно всего 199.1..201.7 c на весь экран), отчёт
   раз в 20 с в кадр не попадает.
2. **Кириллица не рисуется вообще.** `a41_screenlog` рисует шрифтом
   `font_vga_8x16` и в `sl_puts()` отбрасывает всё вне `0x20..0x7e`
   (`if (ch <= ' ' || ch >= 0x7f) continue;`). UTF-8 кириллица — байты
   `0xD0`/`0xD1`, то есть каждая русская буква молча выпадает, и от сообщения
   остаются одни пробелы с ASCII-огрызками. Отсюда «вывод в кодах вместо
   символов».

Изменения (только cmdline и initramfs):

- diag-cmdline: `loglevel=4` → **`loglevel=3`** — отсекает и `pr_err` вендорских
  драйверов; паника (уровень 0) видна всегда, настоящие ошибки остаются в
  ring buffer для `dmesg` через USB-консоль;
- `msg()` печатает в `/dev/kmsg` уровень **`<2>` (KERN_CRIT)** — при
  `console_loglevel=3` проходит только он; `quiet_screen` ставит `3 3 1 7` и
  выталкивает кадр 80 пустыми строками уровня 2;
- **все экранные строки переведены на английский ASCII** (русскими остались
  только комментарии в `init`): `ERROR: no UDC after 20s`, `TIMEOUT: write '…' to
  UDC did not return in 10s - kernel stuck in bind/unbind`, `step 1/2: …`;
- отчёт печатается с номером (`========== usb report #N ==========`) и разбит на
  короткие строки (≤66 символов — ширина экрана при scale=2), добавлен
  `usb_en=`, чтобы видеть результат шага 2 доктора;
- `initramfs/build.sh` падает, если вне комментариев в `initramfs/init` есть
  байты вне `0x00..0x7f` — регресс «дописал сообщение по-русски» не доживёт до
  телефона.

Артефакты v14:

| Артефакт | md5 | Что внутри |
|---|---|---|
| `out/Image.gz` | `8432ab81f4dd2a844838584c81e572fe` | v10 (без изменений) |
| `out/initramfs.cpio.gz` | `811429f4a07afabf929acaa6064aad0d` | ASCII-сообщения, `<2>`, `usb report #N` |
| `out/boot-diag.img` | `5b6131ad144c224202154e4bfbcfb4e9` | cmdline `loglevel=3` + `a41.debug` |

**v15 (проверка «жив ли init вообще»).** Ядро не менялось.

Фотография v14 показала **пустой
экран**: видны только четыре строки OSD драйвера, текстового лога нет вообще.
Расшифровка OSD: `t=17179622s` — это `jiffies/HZ` при `HZ=250`, то есть uptime =
`17179622 - 17179569 = 53 c` (константа `INITIAL_JIFFIES/HZ = 2^32/250 - 300`);
`pk=97` — 97 вытолкнутых кадров ≈ 48 c работы тика (500 мс) ⇒ драйвер жив,
панель обновляется, значит пустой экран — это действительно пустой буфер.

Дальше — решающий факт: **вибрации при загрузке не было**. `init` вибрирует
(`beeps`) уже на третьей строке после `mount`, до любого USB-кода. Вместе с
пустым логом это значит, что до экрана не доходит **ни одна** строка init, и
объяснять это фильтром уровня нельзя.

Проверенные и отброшенные версии:

- `/dev` пуст? Нет: `CONFIG_DEVTMPFS=y` и `CONFIG_DEVTMPFS_MOUNT=y` — ядро само
  монтирует devtmpfs на `/dev`, узлы `kmsg`/`console`/`fb0` есть всегда
  (`initramfs/build.sh` кладёт `dev` пустым каталогом, это нормально);
- `/dev/kmsg` не принимает записи? Нет: `devkmsg_log` по умолчанию `ON`
  (`DEVKMSG_LOG_MASK_DEFAULT`), `printk.devkmsg=off` в cmdline нет;
- фильтр уровня? `suppress_message_printing(2)` при `console_loglevel=3`
  возвращает false, то есть `<2>` обязан печататься. Поэтому `msg()` переведён
  на `<1>` (KERN_ALERT) — у него запас до `console_loglevel=2`.

Что сделано в v15, чтобы получить ответ на одной фотографии:

- режим экрана вынесен в cmdline: `a41.screen=quiet|loud`. **loud** ставит
  `echo 8 > /proc/sys/kernel/printk` сразу после монтирования `proc` и запрещает
  `quiet_screen` (он в этом режиме — no-op с сообщением). Спам вендорских
  драйверов идёт из ядра и до экрана доходит всегда (фото 14:38/14:49 забиты
  им), поэтому:
  **спам появился ⇒ initramfs-init выполняется**; **экран пуст ⇒ init не
  запускается или падает в первых строках**;
- `ensure_dev_nodes()` — если `devtmpfs` почему-то окажется не смонтирован,
  `mdev -s` создаёт только узлы с записями в `/sys/class`, а `kmsg`, `console`,
  `null` там не значатся. Функция делает `mknod` для них и печатает
  `dev nodes: kmsg=… console=… fb0=… root=devtmpfs|tmpfs+mdev`;
- `PROBE0` уровнем 0 (EMERG) — печатается даже при `console_loglevel=1`:
  `<0>[a41-init] PROBE0 emerg: userspace has kmsg`;
- заливка 80 пустых строк из `quiet_screen` убрана: при `loglevel=3` кадр и так
  почти пуст, а флуд закрывал экран целиком, если печать обрывалась;
- `stage <N> "<текст>"` — строка `S<N> up=<uptime>s: …` плюс один короткий «пик»
  вибрацией. Вибро-канал идёт через `sysfs` и не зависит ни от `/dev`, ни от
  printk: сколько «пиков» услышали — на таком этапе init и находится (1 —
  старт гаджета, 2 — экран приглушён, 3 — гаджет сконфигурирован, 4 — отчёты
  пошли, 5 — `usb_doctor` закончил);
- `heartbeat()` в фоне: `hb=<N> up=<uptime>s udc=[<имя>]` каждые 10 с — видно,
  что init жив и что он видит в `/sys/class/udc`;
- `setup_gadget` вызывается в `if`, и результат печатается как `S3` (успех или
  `gadget setup FAILED`).

Артефакты v15:

| Артефакт | md5 | Что внутри |
|---|---|---|
| `out/Image.gz` | `8432ab81f4dd2a844838584c81e572fe` | v10 (без изменений) |
| `out/initramfs.cpio.gz` | `15b7adb80cab4ef758d166f28a1cc0ab` | `a41.screen=loud`, `ensure_dev_nodes`, `PROBE0`, `stage`, `heartbeat`, `msg` уровня 1 |
| `out/boot-diag.img` | `cd2eb5ffb633e8a3b8c15ac94f2609a4` | cmdline `loglevel=3 … a41.debug a41.screen=loud` |

> Что читать на фото v15: если экран забит `s2mu106_test_read` / `Power/swap` —
> init работает, и тогда следующая проблема в `msg()`; если между спамом
> попадаются строки `[a41-init]` — работает и то, и другое; если экран так и
> пуст — initramfs не запускается, и дальше проверяется упаковка `boot.img`
> (размер/смещение ramdisk, `CONFIG_RD_GZIP`, наличие `/init` и `/bin/busybox`).

> ⚠️ Урок v15: `a41.screen=loud` применяет **сам init**, поэтому при мёртвом
> init экран так же пуст, и тест ничего не различает. Плюс `console=tty0` в
> diag-cmdline нет вовсе (`console=ttyGS0,115200`), а `ttyGS0` создаёт
> initramfs — то есть до `setup_gadget` ядерной консоли не существует, и
> пустой экран ничего не доказывает ни в одну сторону.

**v16 — проба окружения в драйвере экрана.** Ответ на «работает ли userspace»
теперь не зависит ни от init, ни от printk: строка `pid1=…` рисуется прямо в
кадр (пятая статусная строка, `SL_ST_ROWS` 4 → 5).

Зачем понадобилось: единственным «независимым» сигналом считалась вибрация, но
`vibrate()` пишет в `/sys/class/timed_output/vibrator/enable` — узел создаёт
`sec_vibrator_probe()` (`class_create("timed_output")` +
`device_create(..., "vibrator")`), и если haptic-часть `s2mu106` не поднялась,
узла нет и `vibrate` молча ничего не делает. То есть «нет вибрации» ≠ «init не
работает». Проба драйвера снимает это ограничение полностью: она видна на
экране даже когда в системе нет ни одного процесса.

Что печатается (`sl_env()` в `a41_screenlog.c`, обновление раз в 2 c):

| Поле | Как читать |
|---|---|
| `pid1=[sh]` / `[init]` | процесс 1 — это наш initramfs-init: `/init` у нас начинается с `#!/bin/busybox sh` |
| `pid1=[systemd]` | ядро ушло в настоящий rootfs, initramfs не выполнился (или выполнился и сделал `switch_root`) |
| `pid1=[none]` | userspace не запускался вообще |
| `n=<N>` | число процессов; 0..100 = userspace нет, сотни = есть |
| `r=rootfs` | корень PID 1 — initramfs (значит `switch_root` не было) |
| `r=ext4` | корень PID 1 — rootfs на разделе, `switch_root` прошёл |
| `L=<0..15>` | `console_printk[0]`, т.е. `console_loglevel`: в режиме `loud` init ставит 8 — если `pid1=[sh]`, но `L=3`, init не дошёл до этой строки |
| `i=1 b=1` | в корне workqueue есть `/init` и `/bin/busybox` — **cpio распакован ядром** (workqueue наследует корень `init_task`/`kthreadd`, то есть initramfs, а не rootfs) |
| `i=0` | ramdisk не распакован: смотреть `rd=` и упаковку `boot.img` |
| `rd=1/0` | есть ли в `/chosen` свойство `linux,initrd-start`: 0 = загрузчик не передал ядру ramdisk |

Почему именно `kern_path("/init")` из workqueue отвечает на вопрос «распакован
ли cpio»: `kthreadd` создаётся в `rest_init()` с `CLONE_FS` от `init_task`, а
kworker'ы форкаются от него без `CLONE_FS` — то есть получают **копию** корня
`init_task`, а это ровно тот `rootfs`, в который `populate_rootfs()` разложил
initramfs. `switch_root` пользователя этот корень у PID 1 меняет, а у
workqueue — нет, поэтому проба видит именно initramfs.

Ограничения пробы (честно): она не различает «ramdisk передан, но повреждён» и
«ramdisk не передан» — для этого есть `rd=`; и не видит узлы, которые init
монтирует уже после старта (`/sys`, `/proc` в её корне не смонтированы).

Артефакты v16:

| Артефакт | md5 | Что внутри |
|---|---|---|
| `out/Image.gz` | `6c511b09a8e01c0993080c9074989e7e` | проба `sl_env()`, `SL_ST_ROWS=5`, строка `pid1=[…] n= r= L= i= b= rd=`, `v16` в st1 |
| `out/initramfs.cpio.gz` | `eda01631a2343ee1ddbd607770a8abc1` | код v15 (изменены только комментарии о вибро-маркерах) |
| `out/boot-diag.img` | `e27a4a754c8703431ae13af82bb644a7` | cmdline `loglevel=3 … a41.debug a41.screen=quiet` |

> Что читать на фото v16: первым делом пятую строку `pid1=…`. Дальше:
> `i=1 b=1 rd=1` при `pid1=[none]`/`n=1` — cpio распакован, но `/init` не
> запустился (exec/шелл); `i=0 rd=0` — загрузчик не отдал ramdisk, чинить
> упаковку `boot.img`; `pid1=[sh]` и `L=8` — init работает, и проблема только
> в канале `printk`/`/dev/kmsg`.

**Результат фото v16 (12.12, прошито в 15:47).** Экран пуст (строк
`[a41-init]` нет), а пятая строка кадра стабильно:

```
pid1=[init] n=? r=? L=3 i=1 b=1 rd=1
```

Что из этого следует однозначно:

- `rd=1` — загрузчик передал ядру ramdisk (в `/chosen` есть
  `linux,initrd-start`);
- `i=1 b=1` — `/init` и `/bin/busybox` лежат в корне, который видит workqueue,
  то есть cpio распакован ядром;
- `pid1=[init]` — процесс 1 есть, `comm` = `init`. Проверено локально: для
  `#!/bin/sh`-скрипта ядро ставит `comm` по имени скрипта (`/tmp/t.sh` →
  `comm=t.sh`), значит **exec `/init` прошёл** и PID 1 — это наш шелл, а не
  «ядро не нашло init» (иначе был бы panic «No working init found»);
- `L=3` в режиме `quiet` ни о чём не говорит: init сам пишет `3 3 1 7` в
  `quiet_screen()` (урок v15).

Итог v16: ядро, ramdisk и exec работают; «тишина на экране» — это либо
застревание init до первой записи в `/dev/kmsg`, либо мёртвый канал `msg()`.
Различить это v16 не мог: ни состояния PID 1, ни содержимого окружения в кадре
не было.

**v17 — стадия init в кадре (`/a41-stage`) + флаги окружения.** Строк
диагностики стало семь (`SL_ST_ROWS` 5 → 7):

| Строка | Что показывает |
|---|---|
| 1–4 | как раньше (`pk=`, `sm=`, буферы, размеры кадра) |
| 5 | `pid1=[…] n= r= L= i= b= rd=` (проба v16) |
| 6 | `S=…` — содержимое `/a41-stage`, которое пишет сам init |
| 7 | `st= m= k= c= t= u= d=` — состояние PID 1 и наличие узлов |

Почему отдельный файл, а не ещё один printk: `printf '%s' "$*" > /a41-stage`
— это перенаправление **самого шелла**. Ему не нужны ни applet'ы busybox, ни
`/dev`, ни `/proc`, поэтому стадия видна даже если у init не работает вообще
ничего. Драйвер читает файл из workqueue (`filp_open` + `kernel_read`):
корень workqueue — это rootfs initramfs, и он же корень PID 1 в таблице
монтирования (`kthreadd` форкнут от `init_task` с `CLONE_FS` и общим
`nsproxy`), так что файл остаётся видимым и после `mount -t proc /proc`.

Маркеры в `init` (функция `mark()`, её же вызывает `stage()` перед вибро-пиком):

| `S=` | Момент |
|---|---|
| `01 init started` | шелл исполнил `/init` (первая же строка скрипта) |
| `02 applets: mount=…` | результат `busybox --install -s /bin` (+ ручные ссылки, если не сработало) |
| `03 / 04 / 05` | попытки mount proc / sysfs / devtmpfs |
| `08 mounts done` | монтирования закончены |
| `09 / 10` | создание узлов `/dev`, запись `PROBE0` в `/dev/kmsg` |
| `11 fill_fb 200` | дошли до заливки экрана |
| `12 opts: …` | разобрали cmdline (`net`, `root`, `screen`, `debug`) |
| `13 / 14 / 15` | создание гаджета / ожидание UDC / бинд UDC |
| `20 / 21 / 22 / 23` | поиск rootfs, монтирование, `switch_root` |
| `30 idle_forever` | дошли до бесконечного ожидания (PID 1 живёт, паники нет) |

Расшифровка седьмой строки:

| Поле | Как читать |
|---|---|
| `st=R` | PID 1 крутится на CPU (шелл что-то делает либо busy-loop) |
| `st=S` | спит: ждёт в syscall — смотреть последний `S=` и следующую за ним команду |
| `st=D` | непрерываемый сон в драйвере (например, застрявший бинд UDC) |
| `st=Z/X` | зомби/выходит — init умер, дальше паника ядра |
| `m=` | есть `/bin/mount` — симлинки applet'ов на месте |
| `k=` | есть `/dev/kmsg` — жив ли канал `msg()` (printk) |
| `c=` | есть `/dev/console` |
| `t=` | есть `/dev/ttyGS0` — ACM-функция гаджета поднялась |
| `u=` | есть `/sys/kernel/config/usb_gadget/a41` — гаджет создан в configfs |
| `d=` | есть `/dev/fb0` |

Заодно в `init` усилена установка applet'ов: `busybox --install -s /bin`
выполняется с явным каталогом (по умолчанию он и так `/bin`), а если
`/bin/mount` после этого нет — ссылки создаются вручную через
`busybox ln -sf busybox`. Без этого `mount`/`mknod`/`cat` не существуют как
команды, каждая строка init молча падает с «command not found», а stderr уходит
в никуда, потому что `/dev/console` ещё не создан — ровно «мёртвый init» при
живом шелле.

Артефакты v17:

| Артефакт | md5 | Что внутри |
|---|---|---|
| `out/Image.gz` | `196fa03a1d6172fde694da2d056e2bcc` | `sl_read_stage()` + `sl_flags()`, `SL_ST_ROWS=7`, `v17` в st1 |
| `out/initramfs.cpio.gz` | `4d07bf287fc888cdc29b626d71896d9a` | `mark()` → `/a41-stage`, явные симлинки applet'ов |
| `out/boot-diag.img` | `d494b928ee4fc6789fdc46f6fbbca678` | тот же cmdline: `loglevel=3 … a41.debug a41.screen=quiet` |

> Что читать на фото v17: строку 6 (`S=…`) и `st=` из строки 7.
> `S=01` + `st=S` — шелл завис на установке applet'ов; `S=03` — на `mount -t
> proc`; `S=<no stage file>` при `pid1=[init]` — файл не создан, то есть в
> `/init` не попали (смотреть `b=`); `S=30` — init дошёл до `idle_forever`,
> дальше виноват только канал вывода.

### Результат v17: USB перечислился на хосте

Фото (через минуту после загрузки): `S=S5  up=32.98s  usb_doctor_done: ttyGS0=yes usb0=no`.
Кабель ещё не был вставлен, но это уже не важно — вот что увидел хост после
подключения:

```
Bus 001 Device 054: ID 1d6b:0104 Linux Foundation Multifunction Composite Gadget
  iProduct  Galaxy A41 (Debian), bNumInterfaces 4
  if#0  bInterfaceClass 2 (Communications) / SubClass 2 (Abstract modem)  → cdc_acm
  if#1  bInterfaceClass 10 (CDC Data)                                     → cdc_acm
  if#2  bInterfaceClass 224 (Wireless) / SubClass 1 (Radio Frequency)     → rndis_host
  if#3  bInterfaceClass 10 (CDC Data)                                     → rndis_host
/dev/ttyACM0                 cdc_acm
enx<MAC>                      rndis_host 1-7:1.2
```

Читается так:

- `ttyGS0=yes` **и** `/dev/ttyACM0` на хосте — ACM-функция поднялась и
  хост её перечислил;
- `if#2 224/1` + интерфейс `enx…` на хосте под `rndis_host` — RNDIS-функция
  тоже поднялась, а её netdev создаётся в `rndis_bind()` → `gether_setup()`,
  т.е. **netdev на телефоне существует** (называется `rndis0`, см. ниже);
  `usb0=no` в строке — ошибка пробы, а не отсутствие интерфейса;
- интерфейсы 0/1 и 2/3 — это одна «мультифункциональная» конфигурация `c.1`,
  значит `ln -sf functions/... configs/c.1/` и бинд UDC прошли целиком;
- `MUIC` переключил COM1/COM2 в AP: до этого телефон в хостовом `lsusb` не
  появлялся вообще (см. шаг 2 `usb_doctor`).

`S=S5` — не зависание, а **последний маркер отладочной ветки**: после
`stage 5` идут `console_shell` (запускает шелл на `ttyGS0` в фоне) и `sh`
в интерактивном ожидании, `idle_forever` в `a41.debug` не достигается. То есть
на момент фото PID 1 стоял в `read()` отладочного шелла — и это правильное
состояние, из него телефон управляется по USB.

`NETDEV WATCHDOG: transmit queue 0 timed out` на хосте — следствие того, что
netdev на телефоне никто не поднял (`ip link set … up` делает init до
`usb_doctor`, но после перепривязки UDC в шаге 1 netdev создаётся заново и
остаётся down; хост шлёт кадры в никуда, carrier не поднимается).

Отсюда задачи v18 — сделаны (ядро не менялось, только `initramfs/init`):

1. `netdev` поднимается повторно после перепривязки UDC: из блока в конце
   `setup_gadget` вынесены `net_name()` (первый из `usb* rndis* ecm* ncm* eth*`
   в `/sys/class/net`, без `basename` — функция может понадобиться до установки
   applet'ов) и `net_up()` (`ip link set … up` + `172.16.42.2/24`). `net_up`
   вызывается после первого бинда **и** в `usb_doctor` шаг 1 сразу после
   повторного бинда;
2. в отчёте вместо `usb0=no` печатается реальный список:
   `net=[rndis0 …]`, а в `stage 5` — `net=$(net_name)`;
3. `a41.debug` больше не упирается в шелл: после `console_shell` init идёт к
   rootfs (`mark 16`), монтирует его и **останавливается** (`mark 24`,
   `switch_root` в отладочном образе не делается — иначе теряется консоль на
   `ttyGS0`). Так на фото видно, нашёлся ли `/dev/mmcblk0p52` и смонтировался
   ли ext4, без риска уйти в rootfs без getty;
4. в `init` добавлена `INIT_V=18`: она печатается в маркерах (`S=01 init v18
   started`, `S=S5 v18 usb_doctor done`) — по фото видно, какой именно
   initramfs загрузился, независимо от версии драйвера в строке 1.

Артефакты v18:

| Артефакт | md5 | Что внутри |
|---|---|---|
| `out/Image.gz` | `196fa03a1d6172fde694da2d056e2bcc` | без изменений (драйвер v17) |
| `out/initramfs.cpio.gz` | `c5dccc499740c75915643297c0f11d31` | `net_up()`/`net_name()` (+`rndis*`), `INIT_V=18`, `mark 16/24` |
| `out/boot-diag.img` | `70b54a54c5dfbd07f8a2b47aab937dd9` | тот же cmdline (`a41.debug a41.screen=quiet`) |
| `out/boot.img` | `3fc4d7cc35a0b16d07b6776c0d755f42` | **нормальный** профиль: без `a41.debug`, `console=ttyGS0 console=tty0`, `loglevel=8` — им делается первый `switch_root` |

### v18 на телефоне: netdev называется `rndis0`, rootfs уже на месте

Первое, что дал живой отладочный шелл на `ttyGS0` (проба одним заходом,
`scripts/acm-probe.sh`):

```
/ # ls /sys/class/net
ccmni-lan  ifb0  ip6_vti0  lo  rmnet0 … rmnet20  rndis0  sit0
/ # ip link set rndis0 up; ip addr add 172.16.42.2/24 dev rndis0
31: rndis0: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500 …
    inet 172.16.42.2/24 scope global rndis0
/ # cat /sys/class/net/rndis0/carrier
1
```

- **`usb0` не существует — интерфейс называется `rndis0`.** В этом ядре
  f_rndis пропатчен Samsung'ом под своё имя (`rndis%d`), штатный `usb%d` не
  используется. Поэтому `usb0=no` в строке отчёта было не «сеть не поднялась»,
  а «проба искала не то имя». В v18 `net_name()` перебирает
  `usb* rndis* ecm* ncm* eth*` (широкий `r*` брать нельзя: рядом живут
  `rmnet0…rmnet20` — модемные, к гаджету отношения не имеют);
- `LOWER_UP` + `carrier=1` после `ip link set up` — хост держит `set_alt(1)`,
  то есть RNDIS-канал рабочий: с этой стороны всё, что нужно для 172.16.42.0/24;
- `mmcblk0` виден целиком (61 ГБ), `mmcblk0p52` = 50 ГБ =
  `LABEL="a41root" TYPE="ext4"`, монтируется (ro) и внутри —
  готовый Debian 12 с `/etc/a41-rootfs`, `systemd`, включёнными
  `serial-getty@ttyGS0` и `ssh`. То есть **rootfs уже прошит**, и до v18 его
  просто ни разу не пытались смонтировать: отладочная ветка упиралась в
  `console_shell` и `switch_root` не делала.
- `/lib/modules` в rootfs пуст — это нормально: весь нужный набор вкомпилирован
  в `Image.gz` (`=y`), отдельных `.ko` нет. Панель/тач работают на встроенных
  драйверах, Wi-Fi поднимается через WMT/CONSYS userspace (`docs/06-wifi.md`).

> Отдельный урок: отладочный шелл на `ttyGS0` умирает по SIGHUP, как только
> хост закрывает порт (`pkill` логгера, отключение `cat`). `console_shell`
> перезапускает его в цикле, но новый экземпляр может остаться без читателя и
> молчать. Поэтому длинные серии команд снимаются **одним** заходом
> (`acm-probe.sh` с `--raw 'cmd1' 'cmd2' …`), а не по одной.

### Результат: v18 доехал до Debian (`switch_root` выполнен)

Тот же `Image.gz` + initramfs v18, но с **нормальным** cmdline (без `a41.debug`)
прошит в `boot` — телефон загрузился в Debian 12 с `mmcblk0p52`, `systemd`
поднял `serial-getty@ttyGS0` и `ssh`, `rndis0` получил `172.16.42.2/24`,
`a41-firstboot.sh` растянул корень до 50 ГБ. То есть ядро + initramfs v18
рабочие целиком. Панель/тач работают на встроенных драйверах; Wi-Fi требует
userspace-лаунчер WMT/CONSYS и firmware из стоковой прошивки (`docs/06-wifi.md`).

Отдельная просьба к ядру на будущее: вендорский спам (`[GAMMA]`,
`mt635x-auxadc`, `USB_ACM gs_start_tx`, heartbeat `a41_screenlog: alive`) идёт в
`ttyGS0` мимо фильтра `console_loglevel` (проверено при `console_loglevel=1`,
см. `04-rootfs.md`), из-за чего serial-консоль неудобна для работы и теряет
эхо. Интерактивно — по ssh через RNDIS; консоль держать открытой
(`scripts/acm-console.py`).



### v19: экран без отладочной графики (режим `clean`), тихая консоль

Замечание с телефона: «на экране отладочные полосы — их бы убрать». Это не
артефакт панели, а штатная подпись кадра в `a41_screenlog` (v8…v18): сетка по
всему экрану, рамка, угловые маркеры, полосы-счётчик буфера, большой индикатор
состояния и 7 строк телеметрии. В рабочем cmdline v18 параметра
`a41screenlog=` не было, поэтому драйвер работал в дефолтном диагностическом
режиме — графика и попадала в готовый образ.

Что залито (v19):

| Что | v18 | v19 |
|---|---|---|
| экран | сетка + рамка + полосы + индикатор + 7 строк телеметрии | только текст лога, белым по чёрному, с первой строки экрана |
| cmdline | `keep_bootcon ignore_loglevel loglevel=8` | `keep_bootcon loglevel=3 a41screenlog=clean` |
| `out/Image.gz` | 14 091 780 Б, `196fa03a1d6172fde694da2d056e2bcc` | `2c0eb7a699521f4debc5c8373caba4c2` (драйвер v19) |
| `out/boot.img` | `3fc4d7cc35a0b16d07b6776c0d755f42` | `9e53a7c2fe54c52d476a9433b9e789a2` |
| `out/initramfs.cpio.gz` | `c5dccc499740c75915643297c0f11d31` | без изменений |

1. В драйвер добавлен третий режим — `a41screenlog=clean` (синоним `quiet`):
   это `text` (без сетки/рамки/полос/индикатора) **плюс** отказ от семи верхних
   статусных строк. В раскладке `SL_ST_ROWS` заменён на
   `st_rows = sl_nostatus ? 0 : SL_ST_ROWS`, блок отрисовки телеметрии (и проба
   `/proc`, которую он читает) обёрнут в `if (!sl_nostatus)`, строка лога
   начинается с `(r + st_rows)`. Итоговая матрица режимов:

   | cmdline | что на экране |
   |---|---|
   | нет параметра | полная диагностика: сетка, рамка, полосы, индикатор, телеметрия |
   | `a41screenlog=static` | то же, но без page flip (изоляция артефактов) |
   | `a41screenlog=text` | текст лога + 7 строк телеметрии (отладка по фото) |
   | `a41screenlog=clean` | только текст лога — режим готового образа |
   | `a41nscreenlog` | драйвер не работает вовсе |

2. Из рабочего cmdline убран `ignore_loglevel`: он отключает
   `suppress_message_printing()`, и в экран и в `ttyGS0` идёт всё, включая
   `[GAMMA]`, `mt635x-auxadc`, `a41_screenlog: alive`. Взамен — `loglevel=3`, та
   же фильтрация, что в diag-профиле (там экран стабильно чистый). Сообщения init
   идут уровнем 1 (`KERN_ALERT`) и проходят при 3; паника — уровень 0.
3. Модулей по-прежнему **нет**: `find out/modules -name '*.ko'` → 0,
   `modules.dep` пуст, `kernel/` пуст — весь нужный набор вкомпилирован в
   `Image.gz`. Значит «поставить модули» на телефон нечего: панель работает
   (экран рисуется), тач тоже — `/dev/input/event*` и `sec_touchscreen` в
   `/proc/bus/input/devices` есть с v18, Wi-Fi — отдельная история (ниже).
   Чтобы это не всплыло молча при следующей смене конфига, в `rootfs/build.sh`
   добавлен шаг «модули ядра в образ»: если в `out/modules/lib/modules/<ver>`
   появится хоть один `*.ko`, дерево целиком копируется в rootfs, а
   `build`/`source`-симлинки на хостовое дерево исходников убираются. Сейчас шаг
   честно печатает «модулей нет (всё вкомпилировано) — пропущен».

4. Прошито 12.12 (`boot` + `userdata` одной сессией Heimdall) и проверено на
   телефоне: `uname -r` → `4.14.186 #45 … 16:45:18` (это v19), `/proc/cmdline`
   содержит `loglevel=3 … a41screenlog=clean`, `df -h /` → `51G`,
   `rndis0` = `172.16.42.2/24` сразу после загрузки, `/dev/input/event0…6`,
   `systemctl --failed` → 0. В консоли после загрузки нет ни `[GAMMA]`, ни
   `mt635x-auxadc`, ни `SHUB/MPU` — `loglevel=3` отсекает их так же, как в
   diag-профиле. Строка драйвера `screen log v9 active (… nostatus=1)` в `dmesg`
   не видна: её вымыло из кольцевого буфера ранним вендорским спамом (самая
   старая запись — `t=1.85 s`, а `console_initcall` идёт раньше). Режим
   подтверждается `/proc/cmdline` и экраном, живость драйвера — heartbeat
   `a41_screenlog: alive`.

### v20: почему в `clean` было «пусто» — окно показа лога

Симптом с телефона: «логов вообще нет; мигает что-то вроде огромного курсора в
правом углу на пол экрана».

Диагностика без фотоаппарата: на телефоне (Debian, есть perl) читаем `/dev/fb0`
и печатаем ASCII-карту кадра (1 символ на клетку глифа 16x32) плюс статистику по
цветам. Что нашлось:

| Наблюдение | Вывод |
|---|---|
| все три кадра почти чёрные; единственное непустое — серый прямоугольник 16x1298 px (`0x808080`) у правого края | «курсор» — не наш: это мусор от загрузчика, он есть только в кадре 0 — отсюда «мигание» |
| белый прямоугольник 200x100, записанный в каждый кадр из userspace, исчезает за ~1 c | кадры заливает наш же `sl_shade_rect`, т.е. драйвер жив и пишет |
| `/proc/mtkfb`: `xres=1080, yres=2400, bpp=32, pages=3, linebytes=4352` | `cols = 1080/(8*2) = 67` → заливка закрывала x 0…1071, а полоса живёт в 1072…1087 и не затиралась |
| `alive … rx=1393 pk=1041`, `/proc/cmdline` c `a41screenlog=clean` | printk доходят, `pan_display` успешен — а текста на экране нет |

Причина пустого экрана — в `sl_render()`:

```c
log_rows = rows - st_rows;        /* 75 строк на 1080x2400 при scale=2 */
first_row = SL_ROWS - log_rows;   /* SL_ROWS = 200 -> окно 125…199 */
```

Буфер текста (`SL_ROWS = 200`) длиннее экрана (75 строк), а окно показа было
прибито к **низу** буфера. Но `sl_row` стартует с 0: пока лог короче экрана,
строки пишутся в `sl_text[0…]` сверху и в окно 125…199 не попадают — рисуется
пустой хвост. Поэтому и в v16…v19 на фото не было строк `[a41-init]`, хотя
статусные строки и отладочная графика (рисуются отдельными вызовами) были видны.

Что исправлено (v20, `screen log v10`):

1. окно показа считается от текущей позиции записи:
   `first_row = sl_row - log_rows + 1` (`< 0 → 0`) — терминальное поведение:
   пока лог короче экрана, он растёт сверху, дальше окно прижимается к низу
   буфера; при сдвиге окна кадр перерисовывается целиком (`sl_win_row`);
2. фон при полной перерисовке заливается на всю ширину строки
   (`ll / sl_bytes` = 1088 px вместо `cols * SL_FONT_W * scale` = 1072) — мусор
   загрузчика в правых пикселях не остаётся ни в одном кадре;
3. в `pr_info` геометрии добавлены `cols/rows/st/log`, баннер — `screen log v10`.

| Артефакт | md5 |
|---|---|
| `out/Image.gz` | `b473dff1ad4664c1b97c4d96ded09dfe` (драйвер v20) |
| `out/boot.img` | `75aaed2dcd6a1f555d8c843812d46db5` |
| `out/boot-v19.img` | предыдущая прошивка (`9e53a7c2fe54c52d476a9433b9e789a2`) |

Как проверять дальше (без фотоаппарата): на телефоне есть perl, скрипты лежат в
репозитории и передаются на телефон по USB-консоли через `scripts/acm-push.sh`:

| Скрипт | Что делает |
|---|---|
| `scripts/fb-stat.pl` | число непустых пикселей, bbox и топ-5 цветов по каждому кадру |
| `scripts/fb-map.pl` | ASCII-карта кадра (1 символ на клетку 16x32, плотность `#`/`+`/`.`) |
| `scripts/fb-ocr.pl` | **читает текст с экрана**: разбирает клетки 8x16 по `font_vga_8x16` (тот же шрифт, что в драйвере) |

```bash
./scripts/acm-push.sh --file scripts/fb-ocr.pl /tmp/fbocr.pl
./scripts/acm-push.sh 'perl /tmp/fbocr.pl 0 0 33'     # строки 0…33 буфера 0
```

Проверено на прошитом v20 (подробности — `05-flash.md`, «Прошито v20»): OCR
прочитал с экрана `[ 2.162974] (1)[1:init][a41-init] dev nodes: kmsg=yes
console=yes fb0=yes root=devtmpfs`, строки идут сверху и переносятся на 67-м
символе, после 50 сообщений в `/dev/kmsg` окно прокрутилось и последняя строка
прижалась к низу; в кадре только белый `0xffffff`, `x` не выходит за 1069 —
полосы загрузчика (`0x808080`) у правого края больше нет.

> ℹ️ Нижняя строка окна — это строка, в которую идёт запись («курсор»): пока
> сообщение не завершилось `\n`, она пустая. Поэтому на «остановившемся» экране
> под текстом видна ровно одна пустая строка — это нормально, а не потеря
> строки: при следующем сообщении она заполняется и текст сдвигается на строку
> вверх (`first_row = cur_row - log_rows + 1`).

### Строки userspace на экране: `a41-screeninfo` (добавлено 2026-12-15)

В рабочем образе после загрузки `console_loglevel` = 3 (cmdline `loglevel=3`,
`/proc/sys/kernel/printk` → `3 4 1 7`), поэтому на экран (и в `ttyGS0`) идут
только записи приоритетов 0..2; всё, что выше — включая `pr_info` вендорских
драйверов — отфильтровано. Глобально поднимать `loglevel` нельзя: на экран
посыплется спам MTK-драйверов (`[mcdi]`, `[GAMMA]`, …). Поэтому полезные строки
пишет пользовательский демон `a41-screeninfo.pl` через `/dev/kmsg` с префиксом
`<2>` (KERN_CRIT) — тот же приём, что у `msg()` initramfs (v14).

Ограничения формата (следствие `sl_write()`):

- только ASCII `0x20..0x7e`: байты UTF-8 кириллицы драйвер молча отбрасывает;
- перенос на 67-м символе строки кадра, а printk добавляет к сообщению префикс
  `[ время]  (cpu)[pid:comm]` (≈30 симв. при запуске `perl script.pl` — comm
  `perl`; ≈42 при запуске скрипта напрямую по shebang — comm `a41-screeninfo.`),
  поэтому текст держим ≤ ~33 символов;
- уровни `<3>`/`<6>` до экрана не доходят: при `console_loglevel=3` они видны
  только в `dmesg`; `rx=` драйвера при этом не меняется. `<2>` проходит:
  `rx=` растёт ровно на длину «префикс + текст + `\n`».

Что печатается: поднятие/опускание `wlan0`, `rndis0`, `eth*`, `enx*`, `usb*` и
полученный IPv4 (`a41: net wlan0 up 192.168.1.57`, `... up no-ip`, `... ip …`,
`... down`, `... gone`), а также батарея (`a41: bat 93% Not charging 26.9C` —
заряд, режим, температура) раз в `--bat-interval` (300 с) и сразу при смене
режима заряда. Полный список строк и команды проверки — `docs/07-power.md`;
демон — `usr/local/bin/a41-screeninfo.pl`, юнит —
`etc/systemd/system/a41-screeninfo.service` (`Restart=always`, включён в
`multi-user.target.wants/`).

Проверено на устройстве (2026-12-15, то же ядро `4.14.186 #63`):

| Что | Результат |
|---|---|
| `/proc/sys/kernel/printk` | `3 4 1 7` → `console_loglevel=3` |
| `<6>`/`<3>` в `/dev/kmsg` | есть в `dmesg`, `a41_screenlog: alive … rx=` не растёт |
| `<2>a41: level2 test` | `rx=1393 → 1440` (+47 = 30 префикс + 16 текст + `\n`) |
| `a41-screeninfo.pl --once` (shebang) | 3 строки, `rx=1440 → 1646` |
| юнит | `enabled`/`active`; в `dmesg` `(4)[1926:a41-screeninfo.]a41: net rndis0 up 172.16.42.2`, у демона — `[pid:perl]a41: net rndis0 up 172.16.42.2`, `a41: net wlan0 down`, `a41: bat 93% Not charging 26.9C` |

Рисование кадров при погашенном экране продолжается (`pk=` в `alive` растёт),
поэтому после включения кнопкой Power (`a41-screen.sh toggle`) на экране уже
актуальные строки.

### Wi-Fi: драйвер вкомпилирован, но нужен userspace CONSYS

`CONFIG_MTK_COMBO=y`, `CONFIG_MTK_COMBO_WIFI=y`,
`CONFIG_MTK_COMBO_CHIP_CONSYS_6768=y`; сборка печатает
`wlan_drv_gen4m/Makefile:432: wlan_6768_axi build-in boot.img` — драйверы
`wmt_drv`/`wlan_drv_gen4m` вкомпилированы (`=y`), отдельных `.ko` нет.

Ядро само чип не поднимает: нужен userspace-протокол `wmt_loader`/`wmt_launcher`
(ROM- и MCU-патчи через `/dev/stpwmt`, STP/BTIF, RF-калибровка). Он реализован
на Perl в `rootfs/overlay/usr/local/bin/a41-wmt-launcher.pl`; после исправления
адреса загрузки PDA-патча (`0x0001c000` вместо `0xf001c000`) калибровка проходит
и появляется `wlan0`. Firmware-файлы CONSYS берутся из стоковой прошивки
(`scripts/extract-stock-firmware.sh` → `/lib/firmware`) и в репозиторий не
входят. Подробности и живая проверка — `docs/06-wifi.md`.

> ⚠️ Без firmware (`WMT_SOC.cfg`) нельзя дергать `wmt_detect`: в ядре #59
> (2026-12-14) исправлен error-path — `wmt_lib_deinit()` теперь no-op, если
> `wmt_lib_init()` не дошёл до успеха, а `mtk_wcn_consys_hw_deinit()` не
> дерегистрирует незарегистрированные platform driver/syscore ops (иначе был
> Oops в `unregister_syscore_ops` и зависший shutdown, см. `docs/07-power.md`).
> В публичном rootfs `a41-wmt-launcher` без firmware вообще не запускается.

> ⚠️ История v9: `init` проверял `/sys/class/udc` **один раз**, а контроллер
> регистрируется позже — роль peripheral включается по `otg_notify` уже после
> старта initramfs. В v8 это маскировал встроенный legacy `g_serial`: он сам
> биндится к UDC, когда тот появляется. В v9 его выключили (он мешал
> configfs-гаджету), и однократная проверка оставила телефон без USB. Теперь
> `setup_gadget` ждёт UDC до 20 с, биндит с повторами и печатает `UDC=<имя>` /
> `ОШИБКА: UDC не появился…`.


```bash
./scripts/build-image.sh          # Docker-образ сборщика (Ubuntu 22.04 + aarch64 GCC 11)
./scripts/apply-a31-fixes.sh      # идемпотентные патчи дерева
./scripts/apply-a41-ups-kernel.sh # патч A41 UPS (sec_battery, см. docs/07-power.md)
./scripts/kernel-config.sh        # a41_defconfig + фрагмент → configs/a41-target.config
./scripts/kernel-build.sh         # Image.gz + модули → out/
./scripts/auto-fix-includes.sh    # при новых ошибках include — авто-поиск -I (+ сборка)
./scripts/pack-bootimg.sh         # Image.gz + initramfs.cpio.gz → out/boot.img
```

## Результат сборки

Таблица ниже — первая собранная версия; актуальные артефакты пересобираются
скриптами, а на устройстве проверены последующие сборки (включая `4.14.186 #55`
с исправлением `mt_power_off` — см. `docs/07-power.md`, и Wi-Fi — `docs/06-wifi.md`).

| Артефакт | Значение |
|---|---|
| `Linux version` | `4.14.186 … #2 SMP PREEMPT` (GCC 11.4.0 Ubuntu) |
| `out/Image.gz` | 14 МБ (несжатый `Image` — 33.6 МБ, поэтому gzip обязателен) |
| модули `.ko` | **0** — connsys и прочее встроены в ядро (`=y`) |
| `out/boot.img` | 15 МБ, AOSP header v2, kernel @ `0x40080000`, ramdisk @ `0x47c80000` |

Сборка шла итерациями `auto-fix-includes.sh`: он парсит `fatal error: X.h`,
ищет заголовок в дереве (с приоритетом путей mt6768), дописывает `-I` в
`configs/extra-includes.txt` и перезапускает `make`.

### Ошибка линковки SDP (последняя)

`security/sdp/dek_aes.o` → `undefined reference to sdp_crypto_generate_key`.
Причина: `CONFIG_SDP=y` в дефконфиге, а `CONFIG_FSCRYPT_SDP` — нет, из-за чего
`fs/crypto/sdp/sdp_crypto.o` не собирается. Лечение — `CONFIG_FSCRYPT_SDP=y`
в фрагменте (как в стоковом конфиге устройства).

## Особенности платформы (унаследовано от A31)

- **Ядро обязательно gzip**: раздел `boot` — ровно 32 МБ, несжатый `Image` ~30 МБ.
- `boot.img` — стандартный **AOSP v2**, без MediaTek-заголовка (проверено на A31,
  адреса `base=0x40078000`, `kernel=0x8000`, `ramdisk=0x07c08000`, `tags=0x0bc08000`).
- Драйверы connsys (`wmt_drv`, `wlan_drv_gen4m`) — **built-in**, отдельных `.ko` нет.
- **DTB лежит в самом `boot.img`**, а не в `dtbo`. Замерено на стоковом
  `A415FXXS8DXE2`: `dtb_size = 99303`, `dtb_addr = 0x4bc80000`
  (= `base + 0x0bc08000`, т.е. совпадает с `tags_addr`), имя платы `SRPTA31A008`.
  Раздел `dtbo` — это оверлеи поверх базового дерева.
- Наш defconfig собран **без** `CONFIG_BUILD_ARM64_APPENDED_DTB_IMAGE` (`# is not
  set`), и в `out/Image.gz` нет FDT-магии вообще. Значит `boot.img` **обязан**
  нести DTB: при `dtb_size = 0` загрузчик не передаст ядру дерево устройств.
  Источник — стоковый `out/backup/stock-boot.dtb` (извлекает `check-gate0.sh`),
  подключается в `pack-bootimg.sh` через `--dtb` / `--dtb_offset`.
  ⚠️ Библиотека `mkbootimg.py` раньше писала `dtb_size = 0` по ошибочному
  предположению «DTB в dtbo» — комментарий исправлен.

## Упаковка boot.img

```bash
./scripts/pack-bootimg.sh     # out/Image.gz + out/initramfs.cpio.gz -> out/boot.img
```

Результат проверяется `toolchain/mkbootimg/parse_bootimg.py` и `unpack_bootimg.py`
(round-trip: kernel/ramdisk внутри побайтово равны исходникам). Скрипт сам следит,
чтобы `boot.img` не превысил 32 МБ — размер раздела BOOT.
