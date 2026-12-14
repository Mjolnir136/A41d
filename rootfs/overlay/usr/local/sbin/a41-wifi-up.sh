#!/bin/sh
# a41-wifi-up.sh — поднять CONSYS/MT6768 Wi-Fi (power-on + wlan0).
#
# Запускается сервисом a41-wifi.service ПОСЛЕ a41-wmt-launcher.service
# (лаунчер должен держать /dev/stpwmt и отдавать ROM/MCU-патчи во время
# power-on). Ключевой момент — адрес PDA-патча в лаунчере: 0x0001c000
# (из заголовка файла), иначе ядро грузит MCU-патч мимо и RF-калибровка
# (0x14) не отвечает (rx:0) — см. docs/06-wifi.md.
#
# Профиль конкретной сети в образ НЕ входит (это персональные данные). Если
# файла /etc/wpa_supplicant/wpa_supplicant-wlan0.conf нет, скрипт только
# поднимает wlan0 (bring-up + RF-калибровка) и выходит. Сеть настраивается
# уже на устройстве после прошивки: a41-wifi-setup.sh "<SSID>" "<пароль>".
set -u

CONF=/etc/wpa_supplicant/wpa_supplicant-wlan0.conf

# 0) Без firmware CONSYS (ONFI/ROM/MCU-патчи из стоковой прошивки Samsung)
#    power-on зависнет в request_firmware на 60 с. В публичном образе этих
#    проприетарных файлов нет — честно пропускаем Wi-Fi, не шумя в journal.
FW_DIR=/lib/firmware
fw_missing=0
for f in WMT_SOC.cfg WIFI_RAM_CODE_soc1_0_1a_1.bin \
         soc1_0_ram_mcu_1a_1_hdr.bin soc1_0_patch_mcu_1a_1_hdr.bin \
         soc1_0_ram_bt_1a_1_hdr.bin soc1_0_ram_wifi_1a_1_hdr.bin; do
    if [ ! -f "$FW_DIR/$f" ]; then
        echo "a41-wifi: нет $FW_DIR/$f" >&2
        fw_missing=1
    fi
done
if [ "$fw_missing" -eq 1 ]; then
    echo "a41-wifi: firmware CONSYS не установлена — Wi-Fi пропущен (docs/06-wifi.md)." >&2
    echo "a41-wifi: положите firmware из своей стоковой прошивки в $FW_DIR и перезагрузитесь." >&2
    exit 0
fi

# 1) power-on: ядро прогонит ROM+MCU-патчи и RF-калибровку, создаст wlan0.
if [ ! -e /sys/class/net/wlan0 ]; then
    echo -n 1 > /dev/wmtWifi || echo "a41-wifi: write /dev/wmtWifi failed" >&2
fi

# 2) ждём появления netdev (калибровка/инициализация занимает пару секунд).
i=0
while [ ! -e /sys/class/net/wlan0 ] && [ "$i" -lt 40 ]; do
    i=$((i + 1))
    sleep 1
done
if [ ! -e /sys/class/net/wlan0 ]; then
    echo "a41-wifi: wlan0 did not appear" >&2
    exit 1
fi
ip link set wlan0 up 2>/dev/null || true

# 3) профиль сети есть? тогда ассоциируемся (DHCP запустит systemd-networkd по
#    25-wlan0.network). Нет профиля — оставляем wlan0 поднятым и выходим:
#    сеть настраивается на устройстве (a41-wifi-setup.sh), образ не содержит
#    ни SSID, ни пароля.
if [ ! -f "$CONF" ]; then
    echo "a41-wifi: нет $CONF — wlan0 поднят, сеть не настроена." >&2
    echo "a41-wifi: настройте: a41-wifi-setup.sh \"<SSID>\" \"<пароль>\"" >&2
    exit 0
fi

exec wpa_supplicant -i wlan0 -c "$CONF"
