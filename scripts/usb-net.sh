#!/usr/bin/env bash
# Настройка хоста для USB-сети телефона: 172.16.42.1/24 на RNDIS/ECM-интерфейсе.
# Телефон поднимает rndis0 = 172.16.42.2/24 (initramfs: net_up; rootfs:
# 25-usb0.network [Match] Name=rndis0 usb*). Имя host-интерфейса меняется при
# каждом переподключении (f_rndis берёт случайный MAC) — поэтому ищем заново.
#
#   ./scripts/usb-net.sh              # найти интерфейс автоматически
#   ./scripts/usb-net.sh enx0a1b2c3d  # или указать явно
set -euo pipefail

IFACE=${1:-}
if [ -z "$IFACE" ]; then
    IFACE=$(ip -br link | awk '$1 ~ /^(usb|enx|enp.*u[0-9])/ {print $1; exit}')
fi
[ -n "$IFACE" ] || { echo "ERROR: USB-интерфейс не найден — телефон ещё не поднял gadget? (ip -br link)"; exit 1; }

echo "интерфейс: $IFACE"
sudo ip addr replace 172.16.42.1/24 dev "$IFACE"
sudo ip link set "$IFACE" up
ip -br addr show "$IFACE"
echo
ping -c 2 -W 2 172.16.42.2 || echo "(ping не прошёл — телефон мог ещё не дойти до сети)"
echo "дальше: ssh root@172.16.42.2   (пароль по умолчанию a41; сразу сменить: passwd)"
