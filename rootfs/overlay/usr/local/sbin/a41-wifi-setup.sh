#!/bin/sh
# a41-wifi-setup.sh — настроить Wi-Fi на A41 ПОСЛЕ прошивки и подключиться.
#
# Профиль сети не входит в образ (персональные данные): этот скрипт пишет его
# в /etc/wpa_supplicant/wpa_supplicant-wlan0.conf уже на устройстве и
# перезапускает a41-wifi.service (bring-up wlan0 + wpa_supplicant).
#
#   a41-wifi-setup.sh "<SSID>" "<пароль>"
set -eu

[ "$#" -eq 2 ] || { echo "usage: $0 <SSID> <passphrase>" >&2; exit 2; }
SSID=$1
PASS=$2
CONF=/etc/wpa_supplicant/wpa_supplicant-wlan0.conf

command -v wpa_passphrase >/dev/null 2>&1 || {
    echo "нет wpa_passphrase (нужен пакет wpasupplicant)" >&2
    exit 1
}

umask 077
# wpa_passphrase выводит и psk=<hex>, и закомментированный открытый пароль
# (#psk="...") — открытую строку убираем, оставляем только hex.
wpa_passphrase "$SSID" "$PASS" | grep -v '^[[:space:]]*#psk=' > "$CONF"
chmod 600 "$CONF"
echo "профиль записан: $CONF (ssid=$SSID)"

echo "перезапуск a41-wifi.service..."
systemctl restart a41-wifi.service
sleep 3
iw dev wlan0 link 2>/dev/null || true
