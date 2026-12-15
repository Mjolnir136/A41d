# Wi-Fi на A41: WMT/CONSYS — работает (2026-12-14)

Дата: 2026-12-14. Wi-Fi поднят на живом устройстве (Debian 12, ядро 4.14.186
`#55`; прошивка boot не менялась): по DHCP получены адрес и маршрут по
умолчанию в локальной сети, интернет работает.
Первопричина прежнего блокера RF-калибровки (`rx:0`) — неверный адрес загрузки
PDA-патча — найдена и устранена: см. «РЕШЕНИЕ: адрес PDA-патча».

## Коротко

| Что | Статус |
|---|---|
| Firmware из стоковой `vendor` | есть, лежат в `/lib/firmware` |
| `wmt_drv` (built-in, `CONFIG_MTK_COMBO=y`) | `/dev/stpwmt`, `/dev/stpbt`, `/dev/wmtWifi`, драйвер `wlan` |
| ROM-патчи в EMI (`srh_rom_patch`) | скачиваются, CONSYS CPU стартует (`0x18002600 = 0x1d1e`) |
| STP/BTIF-канал | `wmt_core_hw_check: get hwcode (chip id) (0x6768)`; «query A-die» возвращает `0x6631` |
| MCU-патч по PDA (`srh_patch`) | `patch dwn:0 frag(100, 144) ok`, адрес **`0x0001c000`** — из заголовка файла (было `0xf001c000`: причина блокера) |
| RF-калибровка | **работает**: `Calibration end` + `Backup success`, затем `wlan0` (netdev) |
| LDO `vcn18`/`vcn33_*` | в DT нет `*-supply` (и в стоковом DTB тоже!) → драйвер их не трогает; ручное включение калибровку **не починило** |
| Ядро с fallback-фиксом регуляторов | собрано (`out/boot.img`), **не прошито**; причина блокера не в LDO |

Главный прогресс этой сессии: разобран и реализован на Perl весь userspace-протокол
`wmt_loader`/`wmt_launcher` (ioctl-ы, `srh_rom_patch`/`srh_patch`, раскладка
патчей), благодаря чему CONSYS реально стартует и STP/BTIF-канал работает.
Дополнительно распакован стоковый `wmt_drv.ko` из `vendor.img` и сверен с нашей
сборкой — см. «Сверка со стоковым `wmt_drv.ko`». Блокер RF-калибровки **найден
и устранён** (неверный адрес загрузки PDA-патча), Wi-Fi работает и подключается
к настроенной сети — см. «РЕШЕНИЕ: адрес PDA-патча».

## Что уже есть в ядре

| Компонент | Конфиг | Состояние |
|---|---|---|
| `drivers/misc/mediatek/connectivity/wmt_drv` | `CONFIG_MTK_COMBO=y` | built-in, `/dev/stpwmt`/`stpbt` создаются после module init |
| `wlan_drv_gen4m` | `CONFIG_MTK_COMBO_WIFI=y`, чип `CONSYS_6768` | built-in, `wlan0` появляется после `echo 1 > /dev/wmtWifi` |
| `wmt_chrdev_wifi` | — | `/dev/wmtWifi` |
| DT-узел | `consys@18002000` → `mediatek,mt6768-consys` | 10 диапазонов `reg`, `interrupts`, `clocks = <&scpsys SCP_SYS_CONN>` |
| reserved-memory | `consys-reserve-memory` (4.25 МБ, `0xbe000000`) | `of_reserved_mem` отдаёт базу |

Важно: Samsung-овский DTB **не содержит** `vcn18-supply`/`vcn28-supply`/
`vcn33-bt-supply`/`vcn33-wifi-supply` у узла `consys` — и в стоковом
`out/backup/stock-boot.dtb` их тоже нет (сверено парсером FDT: у стокового
`consys@18002000` ровно те же `reg`/`interrupts`/`clocks`/`wifi_ant_swap_gpio`).
То есть стоковый драйвер тоже не управляет LDO через regulator framework,
а полагается на `OP_EN` в PMIC (см. «Регуляторы A-die и калибровка»).
Значит выключенные LDO — не причина отказа калибровки.

## Как устроен запуск (что делают Android-овские `wmt_loader` + `wmt_launcher`)

Ядро **не** поднимает чип само. Порядок такой:

1. `/dev/wmtdetect`:
   - `COMBO_IOCTL_GET_SOC_CHIP_ID` (`0x80047703`) → `0x6768`;
   - `COMBO_IOCTL_MODULE_CLEANUP` (`0x80047705`) — **обязательно**: при загрузке
     ядра `wmt_detect_driver_init()` регистрирует SDIO-драйвер `mtk_sdio_client`,
     а `hif_sdio_init()` в основном стеке регистрирует драйвер с тем же именем.
     Без cleanup `DO_MODULE_INIT` возвращает `-EBUSY` (нет `stpbt`/`wmtWifi`);
   - `COMBO_IOCTL_DO_MODULE_INIT` (`0x80047704`, arg = chip id) → `do_common_drv_init`
     → probe `mtk_wmt` (EMI clear, EMI-MPU, remapping, pinctrl) → init BT/FM/GPS/WLAN.
2. `/dev/stpwmt`:
   - `WMT_IOCTL_WMT_TELL_CHIPID` (`0x4004a017`) — сообщить chip id;
   - `WMT_IOCTL_SET_STP_MODE` (`0x4004a005`, arg `0x23` = `STP_BTIF_FULL | FM_COMM<<4`)
     — без этого `wmt_core_stp_init()` падает с `no hif info!`.
3. Wi-Fi: `echo -n 1 > /dev/wmtWifi` → `wmt_core` power-on:
   - `mtk_wcn_consys_hw_pwr_on` → `polling_consys_chipid` → **ROM-патчи**:
     ядро спрашивает userspace через `read(/dev/stpwmt)` команду `srh_rom_patch`
     и ждёт до 6 с. Userspace должен для каждого типа (`WMTDRV_TYPE_BT=0`,
     `FM=1`, `GPS=2`, `WIFI=3`, `WMT=4`) вызвать
     `WMT_IOCTL_SET_ROM_PATCH_INFO` (`0x4008a01f`, struct
     `{u32 type; u8 addRess[4]; u8 patchName[256]}`), затем `write(/dev/stpwmt, "ok")`;
   - после скачивания патчей ядро снимает reset с CPU CONSYS (`0x10007018[12]`)
     и ждёт `0x18002600 == 0x1d1e` — признак старта ROM;
   - `wmt_core_stp_init` → `wmt_core_hw_check` (register read по STP/BTIF) —
     здесь проверяется, что чип живой и отвечает;
   - `mtk_wcn_soc_sw_init`: ROM-патч **MCU** (PDA, по STP) — ядро снова спрашивает
     userspace командой `srh_patch`, userspace делает
     `WMT_IOCTL_SET_PATCH_NUM` (`0x4004a00e`) + `WMT_IOCTL_SET_PATCH_INFO`
     (`0x4008a00f`, struct `{u32 seq; u8 addRess[4]; u8 patchName[256]}`);
   - RF-калибровка, coex, `wmt reset` (`init_table_3`), регистрация netdev.

Тонкость с `SET_PATCH_NUM`: в `wmt_dev.c` это `static UINT32 pAtchNum`, который
`wmt_dev_patch_info_free()` (MODULE_CLEANUP) **не** сбрасывает. Повторный вызов
возвращает `-1/EPERM` («has set!»), а `SET_PATCH_INFO` без него падает
(«NULL patch info pointer»). Поэтому демон вызывает `SET_PATCH_NUM` в момент
`srh_patch` (когда ядро реально ждёт), а EPERM игнорирует. Без перезагрузки
(или переинициализации модуля) сменить адрес/файл PDA-патча нельзя — ядро
кэширует `pWmtPatchInfo`/`pWmtRomPatchInfo`.

Всё это делает `rootfs/overlay/usr/local/bin/a41-wmt-launcher.pl` (systemd-юнит
`a41-wmt-launcher.service`, включается на boot). Диагностический аналог первого
этапа — `scripts/wmt-bringup.pl`.

### Обмен по STP при power-on (расшифровка дампа `mtk_wcn_stp_dbg_dump_package`)

```
Tx 01 07 01 00 04                -> Rx 02 07 01 00 00                  wmt reset
Tx 01 04 01 00 04                -> Rx 02 04 06 00 00 04 11 00 00 00   query stp default
Tx 01 04 05 00 03 db 0e 68 01    -> Rx 02 04 02 00 00 03               set stp (full mode)
Tx 01 04 01 00 04                -> Rx 02 04 06 00 00 04 db 0e 68 01   query stp
Tx 01 02 05 00 11 68 67 00 00    -> Rx 02 02 01 00 00                  wmt set chipid 0x6768
Tx 01 02 01 00 12                -> Rx 02 02 05 00 00 01 8b 31 66      query A-die -> 0x6631
Tx 01 10 02 00 15 01             -> Rx 02 10 01 00 00                  coex is LTE project
Tx 01 02 04 00 10 03 c0 0e       -> Rx 02 02 01 00 ff                  bt_tssi_from_wifi -> 0xff (норма)
Tx 01 14 01 00 01                -> (тишина, 2 с)                      start RF calibration  <-- БЛОКЕР
```

Полезно: `bt_tssi` с `0xff` — не ошибка нашего стенда: тот же `bt_tssi_from_wifi=3`/
`bt_tssi_target=3776` лежит в стоковом `WMT_SOC.cfg`, и стоковый `sw_init` тоже
логирует `compare get bt tssi value from wifi result error` и продолжает.

## Раскладка патчей (проверено по логам ядра)

Файлы лежат в `/lib/firmware` (из стоковой `vendor`), смещения берутся из их
заголовков (байты 24..27: `0x11`, `offset>>8`, `offset>>16`):

| Файл | Куда | Смещение |
|---|---|---|
| `soc1_0_ram_mcu_1a_1_hdr.bin` | EMI (ROM-патч, тип WMT) | `0x000000` |
| `soc1_0_patch_mcu_1a_1_hdr.bin` | EMI (ROM-патч, тип FM) | `0x01c000` |
| `soc1_0_ram_bt_1a_1_hdr.bin` | EMI (ROM-патч, тип BT) | `0x080000` |
| `soc1_0_ram_wifi_1a_1_hdr.bin` | EMI (ROM-патч, тип WIFI) | `0x140000` |
| `soc1_0_patch_mcu_1a_1_hdr.bin` | PDA по STP (MCU-патч, `srh_patch`) | `0x0001c000` |

EMI в адресном пространстве AP — `0xbe000000` (4.25 МБ). PDA-адрес MCU-патча —
`0x0001c000` (EMI-offset `0x1c000` напрямую, без базы; см. «РЕШЕНИЕ»).

Ошибки, через которые мы прошли (полезно для диагностики):

- `srh_rom_patch` timeout (`wait signal timeout`, 6 с) → нет демона;
- `no hif info!` → не сделан `SET_STP_MODE`;
- `polling_consys_chipid` + `0x18002600 != 0x1d1e` → ROM-патч для WMT положен не
  туда: ROM не стартует, BTIF мёртв (`stp btif write fail … no winspace`);
- PDA-патч `patch dwn:-1 frag(187, 256) fail` → выбран слишком большой файл
  (`ram_mcu`, 105 КБ); с `patch_mcu` (25 КБ) — `frag(100,144) ok`;
- PDA-патч с адресом `0x0001c011` (сырые байты заголовка, без обнуления младшего
  байта) → MCU зависает, `wmt reset` больше не отвечает;
- `read (start RF calibration data) … rx:0` → RF-калибровка не получает ответа:
  MCU-патч грузился по неверному адресу `0xf001c000`, работал только ROM. Решено
  адресом `0x0001c000` — см. «РЕШЕНИЕ: адрес PDA-патча».

## Firmware из стоковой прошивки

`scripts/extract-stock-firmware.sh` (tar → lz4 → sparse → LP → debugfs) достаёт из
`stock/AP_*.tar.md5` файлы `/firmware`:

```
WIFI_RAM_CODE_soc1_0_1a_1.bin   soc1_0_patch_mcu_1a_1_hdr.bin
soc1_0_ram_mcu_1a_1_hdr.bin     soc1_0_ram_bt_1a_1_hdr.bin
soc1_0_ram_wifi_1a_1_hdr.bin    WMT_SOC.cfg  wifi.cfg  WIFI  BT_FW.cfg …
```

Firmware-файлы CONSYS **не входят в git-репозиторий** (это бинарники из вашей
стоковой прошивки), но **входят в публичный `rootfs.img`**: `rootfs/build.sh`
копирует весь `out/stock-firmware/` в `/lib/firmware` (перед сборкой нужно
выполнить `./scripts/extract-stock-firmware.sh`; `WITH_FIRMWARE=0` отключает
этот шаг). В образ попадают только бинарные firmware, без исходников и
результатов декомпиляции.

Если нужно докопировать firmware на уже прошитый телефон:

```sh
scp out/stock-firmware/* root@172.16.42.2:/lib/firmware/
```

`WMT_SOC.cfg` обязателен: без него `wmt_conf_read_file()` идёт в
`request_firmware()`, ждёт 60 с, и весь bring-up выглядит как «зависание».

## Регуляторы A-die и калибровка

В DTB (и в нашем, и в стоковом `out/backup/stock-boot.dtb`) у узла `consys` нет
`vcn18-supply`/`vcn33-*-supply`, поэтому `regulator_get(&pdev->dev, …)` в
`consys_pmic_get_from_dts()` не находит их, и `consys_hw_vcn18_ctrl()` делает
только `KERNEL_upmu_set_reg_value(MT6358_LDO_VCN18_OP_EN, 1)`.

На MT6358 это **два разных регистра**:

| LDO | `CON0` (SW EN, bit0) | `OP_EN` | `OP_CFG` |
|---|---|---|---|
| VCN18 | `0x1c58` | `0x1c5a` | `0x1c60` |
| VCN33 (bt) | `0x1d1c` | `0x1d1e` | `0x1d24` |
| VCN33 (wifi) | `0x1d2a` | — | — |

Изначально (после boot) все `CON0 = 0`, `OP_CFG = 0` (SW-режим), `OP_EN = 1`.
`/sys/class/regulator/*` показывает именно `CON0` (SW EN), поэтому «disabled»
в sysfs не означает, что LDO физически выключен: в SW-режиме нужен `CON0=1`.

Проверено через отладочный узел
`/sys/bus/platform/devices/1000d000.pwrap:mt6358-pmic/mt-pmic/pmic_access`:

```sh
P=…/pmic_access
echo 1c58 > $P; echo "1c58 0x1" > $P   # VCN18     CON0[0] = EN
echo 1d1c > $P; echo "1d1c 0x1" > $P   # VCN33_BT  CON0_0[0]
echo 1d2a > $P; echo "1d2a 0x1" > $P   # VCN33_WIFI CON0_1[0]
```

Что проверено:

- LDO включены (`/sys/…/state = enabled`, `CON0 = 0x1`) → калибровка всё равно
  падает;
- LDO «пинговались» каждые 20 мс во время bring-up (чтобы драйвер не сбросил EN)
  → тоже падает;
- без PDA-патча, без FM-патча в EMI, 12 повторных power-on подряд → всегда
  `read (start RF calibration data) … rx:0`.

Вывод: **LDO не причина**. Ядро с fallback-фиксом (`regulator_get(NULL, …)`,
коммит `7960efe5c`) собрано в `out/boot.img`, но прошивать его ради регуляторов
смысла нет.

## Сверка со стоковым `wmt_drv.ko`

Стоковый модуль лежит в `vendor.img` (`debugfs -R 'dump /lib/modules/wmt_drv.ko …'`),
1.6 МБ, не stripped — его можно дизассемблировать (использовался `capstone`).
Строки/таблицы `init_script` восстанавливаются из `.data` + `.rela.data`
(структура `{cmd, cmdSz, evt, evtSz, str}`), вызовы — по релокациям `CALL26`.

Что выяснилось:

1. **Калибровочная таблица идентична**: `01 14 01 00 01` → `02 14 02 00 00 01`.
2. **Таймауты идентичны**: `WMT_LIB_RX_TIMEOUT = 2000`, `…_EXTEND = 4000`
   (видно в `wmt_ctrl_rx` стокового модуля).
3. **Опции IC идентичны**: `consys_get_options()` в стоке = `0x03180da8`
   (биты 3,5,7,8,10,11,19,20,24,25) — ровно тот же набор, что в нашем
   `consys_get_options()` (`OPT_QUERY_ADIE`, `OPT_WIFI_LTE_COEX`,
   `OPT_BT_TSSI_FROM_WIFI_CONFIG_NEW_OPID`, `OPT_INIT_COEX_BEFORE_RF_CALIBRATION`,
   `OPT_COEX_CONFIG_ADJUST*`, `OPT_WIFI_LTE_COEX_TABLE_3`,
   `OPT_COEX_EXT_ELNA_GAIN_P1_SUPPORT`, `OPT_NORMAL_PATCH_DWN_3`,
   `OPT_PATCH_CHECKSUM`). `OPT_COEX_TDM_REQ_ANTSEL_NUM` (бит 6) не использует
   ни сток, ни мы.
4. **Формат PDA-команды**: `WMT_PATCH_PDA_CFG_CMD` = 21 байт
   (`01 01 11 00 00 <addr:4> <size:4> <key:4> 2f 02 02 00`) и у нас, и в стоке —
   совпадает (прежнее утверждение про «13 байт» было ошибкой).
5. Стоковый лаунчер (`/bin/wmt_launcher`, ARM64, дизассемблирован) в
   `launcher_set_patch_info` берёт «адрес» из 4 байт заголовка патча (смещение
   24), но **обнуляет младший байт** (`strb wzr,[sp,#4]`). Для
   `soc1_0_patch_mcu` байты `11 c0 01 00` → адрес **`0x0001c000`**. Сырые байты
   без обнуления (`0x0001c011`) — ошибка: лишний `0x11` вешает MCU. Именно
   неверный адрес (`0xf001c000`) и был причиной `rx:0` — см. «РЕШЕНИЕ».
6. Стоковый `sw_init` по последовательности таблиц совпадает с нашим
   (wmt reset → set chipid → query A-die → [wifi ext component/coex — по тем же
   опциям] → bt_tssi → ant swap → calibration).
7. В стоковом модуле есть функции, которых нет в нашем исходнике (`adie_workable`,
   GPS L5, `rtc_clock_enable`, обширный `*_dump_mt6768`). При этом
   `mtk_wcn_consys_set_vcn33_1_voltage`/`hw_osc_en_ctrl` — лишь диспетчеры через
   `wmt_consys_ic_ops`, а в структуре MT6768 (`consys_ic_ops_mt6768`) эти поля
   **NULL**, `wifi/bt_vcn33_ctrl` — 8-байтовые заглушки. Значит VCN33/osc у стока
   и у нас одинаково пустые — это не отличие.

Версия модуля несовместима с нашим ядром по vermagic:
`4.14.186-25685771 SMP preempt mod_unload modversions aarch64` (у нас
`4.14.186`, `CONFIG_MODVERSIONS=y`), поэтому просто подсунуть стоковый `.ko`
нельзя.

Разбор воспроизводится скриптом:

```sh
debugfs -R 'dump /lib/modules/wmt_drv.ko /tmp/wmt_drv.ko' vendor.img
python3 scripts/dump-wmt-ko.py /tmp/wmt_drv.ko                 # опции + все init_script
python3 scripts/dump-wmt-ko.py /tmp/wmt_drv.ko --calls wmt_core_init_script
```

## РЕШЕНИЕ: адрес PDA-патча

**Первопричина `rx:0` в RF-калибровке — неверный адрес загрузки MCU-патча
(`srh_patch` → `mtk_wcn_soc_pda_patch_dwn`).** Наш Perl-лаунчер грузил
`soc1_0_patch_mcu_1a_1_hdr.bin` по адресу `0xf001c000` (база `0xf0000000` +
EMI-offset `0x1c000`). Правильный адрес — **`0x0001c000`** (EMI-offset как есть,
без базы). При неверном адресе MCU-патч оказывался не там, после `wmt reset`
работал только ROM: он отвечает на `chipid`/`a-die`/`reset`, но обработчика
калибровки (`0x14`) в ROM нет → команда `start RF calibration data` молчит
(ровно `WMT_LIB_RX_TIMEOUT` = 2 с) и bring-up падал.

### Откуда взялся адрес `0x0001c000`

1. Адрес задаёт **userspace-лаунчер** (ioctl `WMT_IOCTL_SET_PATCH_INFO`,
   `struct WMT_PATCH_INFO { UINT32 dowloadSeq; UINT8 addRess[4]; UINT8 patchName[256]; }`),
   ядро лишь кладёт `addRess[0..3]` в `WMT_PATCH_PDA_CFG_CMD[5..8]`.
2. Разобрали стоковый `/vendor/bin/wmt_launcher` из `vendor.img` (aarch64,
   stripped; capstone + резолв PLT/строк). Функция вокруг `read patch info:0x..`
   делает: `fseek(22)` → читает `u2SwVer`, затем `fread` 4 байт со смещения
   **24** (это и есть `patch info`), и в `launcher_set_patch_info` кладёт их в
   `addRess`, но с `strb wzr,[sp,#4]` — **обнуляет младший байт**.
3. В заголовке `soc1_0_patch_mcu_1a_1_hdr.bin` байты `[24..27] = 11 c0 01 00`.
   Младший байт `0x11` = `patch_num<<4 | patch_seq`; старшие три — адрес.
   После обнуления младшего: `00 c0 01 00` → **`0x0001c000`**.
4. Отсюда же ошибка прежней «диагностики»: `A41_WMT_PATCH_FROM_HDR` брал сырые
   `11 c0 01 00` = `0x0001c011`, и лишний `0x11` уводил запись в мусор
   (MCU зависал). Правильный адрес — строго `0x0001c000`.

Лаунчер (в т.ч. overlay) теперь сам вычисляет адрес из заголовка, как сток:

```perl
$addr = unpack('V', substr($hdr, 24, 4)) & 0xFFFFFF00;   # 0x0001c000
```

### Что подтвердилось на живом устройстве

- `mtk_wcn_soc_do_calibration:Calibration end` — **без** `do calibration failed`;
- `mtk_wcn_soc_calibration_backup: ... gWiFiCalSize=8192 ...` + `Backup success`;
- драйвер `wlan` зарегистрировал `wlan0`;
- `iw dev wlan0 scan` видит сети, `wpa_supplicant` ассоциируется с настроенной
  Wi-Fi-сетью (5 ГГц, −59 dBm, 292 Мбит/с), `systemd-networkd` получает адрес по
  DHCP, маршрут по умолчанию и DNS; наружу TCP работает.

### Что НЕ было причиной (проверено и закрыто)

- **LDO / VCN33 / VCN18 / osc_en_ctrl**: в стоковом `wmt_consys_ic_ops` для
  MT6768 `wifi/bt_vcn33_ctrl` — те же 8-байтовые заглушки (`mov w0,wzr; ret`),
  а `set_vcn33_1_voltage` (+0x248) и `hw_osc_en_ctrl` (+0x260) = **NULL**.
  То есть у стока и у нас эти пути одинаково пустые; PMIC `VCN33_ANA_CON0` уже
  `0x300` (3.5 В), `CON1` `0x5` (NDIS). Порт «`set_vcn33_1_voltage`» бессмыслен.
- **co-clock**: `WMT_SOC.cfg` в стоковой `vendor` тоже `co_clock_flag=1`,
  `bt_tssi_from_wifi=3`, `coex_wmt_ant_mode=1` — совпадает; драйвер включает
  clk buffer (`co clock type(1),turn on clk buf`).
- **таймаут**: в стоковом `wmt_ctrl_rx` те же `0x7d0`(2000 мс) и 4000 мс.
- **формат PDA-команды / `pda_dl_patch_flag` / EMI-раскладка**: совпадают
  (`pda_dl_patch_flag=1`, `emi_phy_addr=0xf0068000`).
- **`bt_tssi_from_wifi` → `0xFF`**: MCU штатно отвечает «не поддержано», это
  не fault — coex дальше инициализируется.

### Прошивка «из коробки» (образ без настроек сети)

Всё, кроме профиля конкретной сети, вшито в `rootfs` и попадает в
`out/rootfs.img` при `./rootfs/build.sh`: firmware CONSYS копируются из
`out/stock-firmware/` (в git-репозиторий они не входят, но в публичный образ
входят — см. выше). Также в образе:

- `etc/systemd/network/25-wlan0.network` — `DHCP=yes` для `wlan0`;
- `usr/local/sbin/a41-wifi-up.sh` + `etc/systemd/system/a41-wifi.service`
  (включён в `multi-user.target.wants`) — после `a41-wmt-launcher.service` пишет
  `1` в `/dev/wmtWifi`, ждёт появления `wlan0` (bring-up + RF-калибровка) и, **если
  есть** профиль `/etc/wpa_supplicant/wpa_supplicant-wlan0.conf`, запускает
  `wpa_supplicant` (DHCP — за `systemd-networkd`); если профиля нет — просто
  оставляет `wlan0` поднятым и завершается успешно;
- `usr/local/sbin/a41-wifi-setup.sh` — хелпер настройки **на устройстве**;
- `etc/wpa_supplicant/wpa_supplicant-wlan0.conf.example` — шаблон-документация.

**SSID и пароль в образ НЕ входят** (персональные данные): профиль создаётся уже
на телефоне после прошивки. В сборку (`rootfs/build.sh`) добавлены пакеты
`wpasupplicant` и `iw`; сервисы `a41-wifi`/`a41-wmt-launcher` включаются в
`_stage2.sh` и проверяются там же.

Сеть после прошивки (один раз):

```sh
a41-wifi-setup.sh "<SSID>" "<пароль>"   # wpa_passphrase -> conf, restart, iw link
```

Проверка:

```sh
systemctl is-active a41-wifi a41-wmt-launcher systemd-networkd
iw dev wlan0 link            # SSID / signal / bitrate
ip -br addr show wlan0       # DHCP-адрес
dmesg | grep -E 'Calibration end|Backup success|do calibration failed'
```

Без профиля (сразу после flash) `a41-wifi-up.sh` пишет в journal
`нет .../wpa_supplicant-wlan0.conf — wlan0 поднят, сеть не настроена` и
завершается; `wlan0` при этом уже есть, `Calibration end`/`Backup success` в dmesg
на месте — это и есть проверка «bring-up из коробки».

Если образ собран без firmware CONSYS (`WITH_FIRMWARE=0`), `a41-wmt-launcher.service` штатно
пропускается (`ConditionPathExists=` для `WMT_SOC.cfg`, `WIFI_RAM_CODE_*` и
патчей), а `a41-wmt-launcher.pl` дополнительно проверяет эти файлы сам и
выходит с кодом 0. После копирования firmware в `/lib/firmware` нужна
перезагрузка — тогда launcher стартует и Wi-Fi поднимается как описано выше.
Без этой защиты вызов `wmt_detect` без `WMT_SOC.cfg` приводил к Oops в ядре и
зависшему shutdown (подробности — `docs/07-power.md`).

Признак успеха bring-up: `Calibration end` **без** `do calibration failed`,
дальше `Backup success` и `wlan0`.

## Кнопка Power

`rootfs/overlay/usr/local/bin/a41-powerkey.pl` + `a41-powerkey.service`: слушает
`/dev/input/eventN` (mtk-kpd), по короткому нажатию переключает экран
(`a41-screen.sh toggle`), по удержанию `KEY_POWER` (по умолчанию 2 с) делает
`systemctl poweroff`. Штатный `systemd-logind` (когда он запущен — в минимальном
образе без D-Bus юнит пропускается, но появляется вместе с `docker.io`) тоже
слушает кнопку, поэтому его действие отключено drop-in'ом `10-a41-powerkey.conf`
(`HandlePowerKey=ignore`, подробности — `docs/07-power.md`). Диагностика кодов
клавиш — `scripts/input-watch.pl`.
