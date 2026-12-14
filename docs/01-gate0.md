# Гейт 0 — страховка перед первой прошивкой

Ничего из этого не делается, пока не собраны и не проверены `boot.img` и rootfs
(Фазы 1–3). Но подготовить стоит заранее, потому что часть шагов требует
физического доступа к телефону и одного `sudo` на хосте.

## 0.1. Что теряется безвозвратно

| Действие | Последствие |
|---|---|
| Разблокировка загрузчика | **Стирание всех данных**; Knox навсегда «сгорает» |
| Knox tripped | Samsung Pay / Pass / Secure Folder / Samsung Health (частично) не работают никогда |
| Запись в `mmcblk0p3` (efs) или `p4` (sec_efs) | **Потеря IMEI и калибровки модема**, восстановления нет |

Всё остальное обратимо: Odin + стоковая прошивка возвращают Android.

## 0.2. Стоковая прошивка (обязательно)

Нужна ровно та сборка, что стоит сейчас: **`A415FXXS8DXE2`** (Android 12, патч 05.2024).
Файлы прошивки в репозиторий не входят и не должны в него попадать.

Скачать через Frija/Samloader (нужен аккаунт/ключ) или с зеркал. Проверить, что
в архиве есть `AP_*.tar.md5` и внутри — `boot.img.lz4`.

```bash
# распаковать boot.img из стоковой прошивки (для сверки заголовка)
tar -xf AP_A415FXXS8DXE2_*.tar.md5 boot.img.lz4
lz4 -d boot.img.lz4 stock-boot.img
python3 toolchain/mkbootimg/parse_bootimg.py stock-boot.img
```

> Если `lz4` нет на хосте — распаковать в контейнере:
> `docker run --rm -v "$PWD":/work -w /work a41-builder lz4 -d boot.img.lz4 stock-boot.img`

**После разбора заполнить `configs/bootimg-a41.env`** реальными значениями
(`base`, offsets, pagesize, header_version, cmdline). Сделано 11.12.2026 — все
шесть полей стока совпали с профилем.

### Как убедиться, что прошивка «та» (имя файла ничего не доказывает)

```bash
# 1. Архив не оборван: читается оглавление и видны все 5 файлов
unzip -l stock/A415FXXS8DXE2_A415FOXM8DXE2_XEF.zip

# 2. Целостность AP: хеш из хвоста .tar.md5 против содержимого tar
python3 scripts/verify-tarmd5.py stock/AP_*.tar.md5
#   → md5: 2c2557565e97d709d9c0b8a129830b78   РЕЗУЛЬТАТ: OK
#   (обычный `md5sum -c` тут ругается: в хвосте лишний пробел и бинарный tar)

# 3. Личность сборки: fingerprint внутри vbmeta.img (лежит в AP)
tar -xf stock/AP_*.tar.md5 vbmeta.img.lz4 && lz4 -d vbmeta.img.lz4 vbmeta.img
strings vbmeta.img | grep -E 'A415|SM-A415'
#   → A415FXXS8DXE2          (номер сборки)
#   → SM-A415F_EUR_XX_MKEY0  (модель + регион + ключ)
```

Сверять с телефоном: `Настройки → О телефоне → Номер сборки` =
`SP1A.210812.016.A415FXXS8DXE2` ⇒ PDA `A415FXXS8DXE2`, модель `SM-A415F`.
Регион в имени (`XEF`, OXM multi-CSC) не важен: прошиваем только `BOOT` и
`USERDATA`, а `CSC`/`CP`/`BL` не трогаем.

## 0.3. Дамп разделов через mtkclient (BROM, root не нужен)

`mtkclient` работает по BROM/preloader, пока телефон выключен. Это единственный
способ снять `boot.img` **без root** и без TWRP.

```bash
# на хосте, без sudo (ставится в ~/.local)
python3 -m pip install --user mtkclient

# телефон выключен, зажать Vol Up+Vol Down (или обе кнопки громкости), подключить кабель
python3 -m mtkclient r boot     boot-stock.img
python3 -m mtkclient r dtbo     dtbo-stock.img
python3 -m mtkclient r vbmeta   vbmeta-stock.img
python3 -m mtkclient r seccfg   seccfg-stock.img   # для разблокировки
```

> Запись в USB-устройства требует прав: нужен либо udev-правило (root),
> либо запуск с `sudo`. Один раз:
> ```bash
> echo 'SUBSYSTEM=="usb", ATTR{idVendor}=="0e8d", MODE="0666"' | sudo tee /etc/udev/rules.d/99-mtk.rules
> sudo udevadm control --reload-rules && sudo udevadm trigger
> ```

### Download Mode — это НЕ BROM

| Режим | Как попасть | Кто говорит по USB | Можно ли читать разделы |
|---|---|---|---|
| Download Mode (Loke/Odin) | Vol Up+Vol Down → кабель → короткое Vol Up | Heimdall / Odin | **Нет** — в Heimdall 1.4.2 нет команды readback (только `detect`, `download-pit`, `print-pit`, `flash`) |
| BROM / preloader | телефон выключен, `mtkclient` уже запущен, затем кабель (держать Vol+/Vol− до детекта) | mtkclient | Да |

Порядок важен: сначала стартует `mtkclient`, **потом** вставляется кабель — утилита
перехватывает preloader в окне ~1–2 с, до того как LK поднимет Download Mode.
Если на экране появился синий «warning» — окно упущено: выдернуть кабель,
выключить телефон (Power ~10 с) и повторить.

Признак успеха в логе: `DeviceClass - BROM` и `CPU: MT6768`. Если mtkclient
падает с `Auth file is needed` — нужен обход SLA/DAA (`python3 -m mtkclient payload`),
лог в студию.

### Дампы не обязательны, если сборка совпадает

Если номер сборки на телефоне = версия скачанной прошивки, то `boot`, `dtbo`,
`vbmeta` из `AP_*.tar.md5` байт-в-байт равны тем, что лежат в телефоне. Тогда дамп
нужен только как страховка (и `seccfg` — чтобы видеть состояние разблокировки).
Дамп становится обязательным, если прошивка не совпала с устройством или качается
с мутного зеркала.


## 0.4. Разблокировка загрузчика

1. Настройки → О телефоне → Номер сборки ×7 → «Для разработчиков».
2. Включить **OEM unlocking** (может требовать интернета/аккаунта Samsung).
3. Выключить телефон.
4. Зажать **Vol Up + Vol Down**, **не отпуская** — подключить USB-кабель.
5. На синем экране — **Vol Up** (продолжить) → Download Mode.
6. Долгое нажатие **Vol Up** для разблокировки (стирает данные).

Проверка: снова войти в Download Mode — если предупреждение о разблокировке
больше не появляется, загрузчик открыт.

## 0.5. Heimdall

```bash
sudo apt install heimdall-flash        # или собрать из исходников
heimdall print-pit --no-reboot         # проверить, что устройство видно
```

### `errno=13` / `libusb requires write access to USB device nodes`

Пакет `heimdall-flash` ставит `60-heimdall-flash.rules`, но там только
`TAG+="uaccess"` — ACL выдаётся **активной локальной сессии** logind. Если сессия
не та (SSH, remote, tmux без seat) — правило не даёт ничего, узел остаётся
`root:root 0664`, и libusb падает с `errno=13`.

Проверить: `getfacl /dev/bus/usb/001/0NN` (нет строки `user:user:rw-`) и
`lsusb | grep 04e8` (PID `685d` = download mode).

Лечится правилом с `MODE` (лежит в репозитории):

```bash
sudo cp configs/99-a41-usb.rules /etc/udev/rules.d/
sudo udevadm control --reload-rules
sudo udevadm trigger --subsystem-match=usb --action=change   # без переподключения
lsusb | grep 04e8
```

Быстрый обход без правил (одноразово): `sudo heimdall print-pit --no-reboot`.

### Разделы — подтверждено `heimdall print-pit`

`/dev/mmcblk0pNN` — ожидаемое имя (PIT `Identifier` = номер GPT-раздела); если в
Linux нумерация окажется иной, rootfs всё равно найдётся по маркеру `/etc/a41-rootfs`.

| Раздел | PIT id | Смещение | Размер | Замечание |
|---|---|---|---|---|
| `EFS` | 3 | 30.5 MiB | 8 MiB | **не трогать** — IMEI |
| `SEC_EFS` | 4 | 38.5 MiB | 8 MiB | **не трогать** |
| `VBMETA` | 31 | 592 MiB | 64 KiB | отключаем verity при нужде |
| `VBMETA_SAMSUNG` | 32 | 592 MiB | 64 KiB | |
| **`BOOT`** | **35** | **640 MiB** | **32 MiB** | наш `boot.img` 14.6 MiB |
| `DTBO` | 36 | 672 MiB | 8 MiB | сток не трогаем |
| `SUPER` | 45 | 736 MiB | 6.4 GiB | Android, нам не нужен |
| **`USERDATA`** | **52** | **8.0 GiB** | «весь остаток» | наш rootfs |

`userdata` в PIT имеет `Partition Block Count: 0` и `FOTA Filename: remained` —
«до конца eMMC» (~50 GiB на 64-ГБ модели). Поэтому 2-ГБ образ заведомо влезает, а
`resize2fs` при первом старте растянет ФС почти на весь диск.

Разбор PIT в таблицу:

```bash
heimdall print-pit --no-reboot > out/logs/pit.txt
python3 scripts/pit-summary.py out/logs/pit.txt        # только важные
python3 scripts/pit-summary.py out/logs/pit.txt --all  # все 57
```

> Одна загрузка в Download Mode = одна команда Heimdall: после `print-pit`
> повторный запуск даёт `Protocol initialisation failed`, нужен перезапуск телефона.

## 0.6. Чек-лист выхода из Гейта 0

Проверка автоматизирована:

```bash
./scripts/check-gate0.sh          # инструменты, прошивка, заголовок, дампы
./scripts/check-gate0.sh path/AP_A415FXXS8DXE2_*.tar.md5   # если прошивка вне stock/
```

Скрипт сам распакует `boot.img.lz4` в `out/backup/stock-boot.img`, разберёт заголовок,
сверит `base`/offsets/`pagesize`/`header_version` с `configs/bootimg-a41.env` и напечатает
готовые строки для замены при расхождении. Код возврата 0 — Гейт пройден.

- [x] OEM unlocking включён
- [x] Стоковая `A415FXXS8DXE2` скачана и лежит на диске
- [x] `stock-boot.img` извлечён, заголовок разобран, `configs/bootimg-a41.env` заполнен
- [x] Прошивка проверена: `md5` AP сошёлся, `vbmeta` → `SM-A415F_EUR_XX` + `A415FXXS8DXE2`
- [x] ~~Дамп `boot/dtbo/vbmeta/seccfg` через mtkclient~~ — не нужен: PDA из `ro.build` совпал с прошивкой, сток байт-в-байт равен устройству
- [x] `out/boot.img` пересобран с DTB (99303 байта) — `check-gate0.sh` подтверждает
- [x] ✅ `heimdall print-pit` прочитан → `out/logs/pit.txt` (57 разделов): `BOOT`=35 (32 MiB), `USERDATA`=52 (весь остаток), `DTBO`=36, `VBMETA`=31
- [x] Загрузчик разблокирован (телефон загружает Debian)
- [x] Данные, которые нужны, сохранены (разблокировка уже выполнена; Android не используется)
