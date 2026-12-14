# Финальный релиз: один файл для пользователей

Скрипт `scripts/make-release.sh` собирает из готовых `out/boot.img`, `out/rootfs.img`
и `out/logs/pit.txt` два взаимозаменяемых комплекта в `dist/`:

| Файл | Кому | Что внутри |
|---|---|---|
| `AP_A41_Debian12_<дата>.tar.md5` | Windows, Odin3 | `boot.img.lz4` + `userdata.img.lz4`, md5-хвост как у Samsung |
| `A41-Debian12-<дата>-linux.tar.gz` | Linux, Heimdall | `out/boot.img`, `out/rootfs.img`, PIT, скрипты, `INSTALL.md`, `SHA256SUMS` |
| `SHA256SUMS-<дата>.txt` | оба | контрольные суммы файлов релиза |

Оба комплекта прошивают только `boot` и `userdata`, не трогают EFS/sec_efs
(`mmcblk0p3/p4`) и рассчитаны на **SM-A415F с уже разблокированным загрузчиком**.
После перезагрузки телефон загружает Debian 12; первый старт долгий — `resize2fs`
растягивает 2 ГБ образа на весь раздел `userdata` (~50 ГБ).
Вход по умолчанию: `root` / `a41` (сменить через `passwd`).

## Что попадает в образ, а что нет

Публичная сборка rootfs делается командой:

```bash
./scripts/extract-stock-firmware.sh   # один раз: бинарные firmware из своей стоковой прошивки
./rootfs/build.sh                     # WITH_FIRMWARE=1 по умолчанию
./scripts/pack-bootimg.sh
./scripts/make-release.sh
```

`rootfs/build.sh`:

- **не вшивает** SSH host-ключи (`/etc/ssh/ssh_host_*`), `machine-id`,
  Wi-Fi-профиль `wpa_supplicant-wlan0.conf` и `random-seed` — всё это
  генерируется на устройстве при первом старте (`a41-firstboot.sh`,
  `systemd-machine-id-setup`);
- по умолчанию копирует **все бинарные firmware** из `out/stock-firmware`
  (Wi-Fi/BT CONSYS, touch, NFC и др.) в `/lib/firmware` — публичный образ
  содержит Wi-Fi firmware, но не исходники и не результаты декомпиляции;
  `WITH_FIRMWARE=0` отключает копирование (тогда `a41-wifi-up.sh` честно
  пропускает Wi-Fi и пишет подсказку в journal, не зависая на 60 с в
  `request_firmware`, а `a41-wmt-launcher.service` вообще не стартует —
  `ConditionPathExists=` + preflight в скрипте; иначе `wmt_detect` без
  `WMT_SOC.cfg` даёт Oops в ядре и зависший shutdown, `docs/07-power.md`);
- всегда создаёт `/lib/firmware` и маскирует пакетный `wpa_supplicant.service`
  (он требует `dbus`, которого в минимальном образе нет; Wi-Fi поднимает
  `a41-wifi.service` напрямую);
- нормализует владельца и права файлов оверлея и firmware (`root:root`,
  каталоги и исполняемые файлы `755`, остальные `644`) — uid сборщика в образ
  не попадает;
- проверяет в конце сборки наличие обязательных firmware Wi-Fi/BT и отсутствие
  перечисленных приватных данных.

`scripts/make-release.sh` дополнительно проверяет `rootfs.img` через `debugfs`:
при наличии host-ключей, `machine-id` или Wi-Fi-профиля отказывается
упаковывать файл; наличие firmware в `/lib/firmware` ожидаемо и логируется
(при отсутствии — предупреждение, что Wi-Fi не заведётся).

Wi-Fi на публичном образе работает из коробки (firmware уже в `/lib/firmware`);
после прошивки остаётся только настроить профиль сети:
`a41-wifi-setup.sh "<SSID>" "<пароль>"` (инструкция в `INSTALL.md` внутри
Linux-комплекта и в `docs/06-wifi.md`).

`configs/bootimg-a41.env` содержит `systemd.unified_cgroup_hierarchy=0` —
cmdline `boot.img` включает cgroup v1 (hybrid), без него Docker на ядре 4.14
падает на eBPF-устройствах (`docs/10-docker.md`). Пакет `docker.io` в
публичный `rootfs.img` не входит: после прошивки его ставят на телефон по
инструкции из `docs/10-docker.md`.

## Проверка

`make-release.sh` сам:

- проверяет `out/rootfs.img` через `e2fsck -fn` и `debugfs`;
- пересчитывает `AP_*.tar.md5` через `scripts/verify-tarmd5.py`;
- распаковывает `boot.img.lz4`/`userdata.img.lz4` из tar и сверяет `cmp` с
  исходными `out/boot.img`/`out/rootfs.img`;
- проверяет читаемость Linux-архива.

Дополнительно перед публикацией полезно вручную проверить Linux-комплект:

```bash
tar -xzf dist/A41-Debian12_<дата>-linux.tar.gz -C /tmp
cd /tmp/A41-Debian12_<дата>
./scripts/flash-a41.sh --dry-run     # покажет heimdall flash --boot ... --userdata ...
```

Odin-файл (`AP_*.tar.md5`) кладётся в слот **AP** в Odin3; остальные слоты
(BL/CP/CSC) не нужны. Если загрузчик не принимает образ — см. раздел про
`vbmeta` в `docs/05-flash.md`.

## Важно

- В git не коммитятся стоковая прошивка, `out/stock-firmware`, готовые
  `out/*.img` и `dist/` (`.gitignore`); релизные файлы прикладывайте к GitHub
  Release вручную. В публичный образ входят только бинарные firmware,
  Debian-пакеты и наши скрипты — исходников и результатов декомпиляции там нет.
- Не раздавайте стоковые `AP_*.tar.md5`: это полная прошивка Samsung, она не
  является частью релиза.
