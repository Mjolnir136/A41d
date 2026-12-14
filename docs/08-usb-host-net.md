# USB host и проводная сеть через USB-Ethernet

Телефон A41 умеет работать **USB-хостом**: при подключении хаба/периферии
Type-C-порт сам переключается из `device/sink` в `host/source`, подаёт 5 В на
VBUS и запускает хост-контроллер MUSB. В ядре ничего дописывать не пришлось —
все нужные драйверы уже вкомпилированы, изменение только в userspace
(конфиг `systemd-networkd`).

Проверено на **Lemorele TC46** (USB-C хаб) с Ethernet-кабелем в локальной сети:
адрес и шлюз получены по DHCP.

## Что получилось (живая проверка)

```
$ cat /sys/class/typec/port0/data_role      → [host] device
$ cat /sys/class/typec/port0/power_role     → [source] sink
$ cat /sys/class/power_supply/otg/online    → 1
```

USB-дерево (`/sys/bus/usb/devices`):

| Путь | Устройство | VID:PID | Драйвер |
|---|---|---|---|
| `1-1` | GenesysLogic USB2.1 Hub | `05e3:0610` | `hub` |
| `1-1.2` | GenesysLogic USB2.0 Hub (внутренний) | `05e3:0608` | `hub` |
| `1-1.3` | Realtek USB 10/100/1000 LAN | `0bda:8153` | `r8152` (v1.09.9), `eth0` → `enx<MAC>` |

Сетевой интерфейс (имя предсказуемое, по MAC; ниже — условные обозначения):

```
enx<MAC>  UP  <LAN-IP>/24
speed=1000 (PHY), USB 2.0 (480 Мбит/с), carrier=1, mtu=1500
```

Маршруты — Ethernet основной, Wi-Fi остаётся резервным:

```
default via <LAN-GW> dev enx<MAC> proto dhcp src <LAN-IP> metric 100
default via <WIFI-GW> dev wlan0   proto dhcp src <WIFI-IP> metric 1024
<LAN-NET>/24 dev enx<MAC> proto kernel scope link src <LAN-IP>
<WIFI-NET>/24 dev wlan0   proto kernel scope link src <WIFI-IP>
```

Что проверено:

- DHCPv4-аренда в локальной сети, шлюз `<LAN-GW>` (`journalctl -u systemd-networkd`:
  `Configuring with /etc/systemd/network/20-lan.network` → `DHCPv4 address ... acquired`);
- SSH на телефон по Ethernet-адресу с хоста (`ssh root@<LAN-IP>`) и по Wi-Fi
  (`root@<WIFI-IP>`) работает одновременно;
- интернет через Ethernet с телефона: `curl -4 http://deb.debian.org/` → HTTP 200,
  `ip route get 8.8.8.8` → `dev enx<MAC> src <LAN-IP>`;
- трафик в обе стороны по SSH (скорость ограничена CPU телефона на шифровании):
  200 МиБ host→phone ≈ 21.5 с (~9.8 МБ/с), phone→host ≈ 10.3 с (~20 МБ/с);
- обратный переход (хаб отключён, телефон снова подключён к ПК) проверен:
  `data_role` → `device`, `power_role` → `sink`, `power_supply/otg/online=0`,
  gadget `musb-hdrc` в состоянии `configured`, `rndis0` снова `172.16.42.2/24`
  (на ПК — `172.16.42.1/24`), SSH с ПК на `172.16.42.2` работает, телефон
  заряжается от USB (`dmesg`: `is_charging = 1`); Ethernet-интерфейс
  (`enx...`) исчезает, маршрут по умолчанию уходит на Wi-Fi.

> Проверено горячее подключение хаба. Перезагрузка с уже подключённым хабом
> отдельно не проверялась; конфиг `20-lan.network` при этом лежит в образе.

## Питание и зарядка через хаб

Хаб можно использовать одновременно как USB-хост (Ethernet) и для питания
телефона, но **зарядка работает только тогда, когда зарядное устройство
подключено в PD-порт хаба**, а не в порт DP. Ethernet-кабель при этом остаётся
в LAN-порту хаба.

Проверено с Lemorele TC46 (зарядка в PD-порту):

```
data_role  → [host] device        # хост-режим сохраняется
power_role → source [sink]        # активен sink (power role swap)
dmesg      → PRSWAP_SRCTOSNK
/sys/class/power_supply/usb/online              → 1
/sys/class/power_supply/s2mu106-charger/online  → 1
is_charging = 1, ichgin ≈ 282–314 mA, current_now ≈ +190 mA
enx<MAC>: link 1000 Мбит/с, 192.168.1.97/24, curl http://deb.debian.org/ → HTTP 200
```

То есть при подключении зарядки в PD-порт контроллер `s2mu106`/PD выполняет
Power Role Swap `source → sink` (`PRSWAP_SRCTOSNK`), зарядник видит вход
`usb/online=1`, батарея заряжается, а USB-хост и Ethernet продолжают
работать. **Правок ядра для зарядки не потребовалось** — вся логика уже в
штатных драйверах `s2mu106`/MUIC/PD.

> После полного заряда (SOC 100 %) `is_charging` становится `0`,
> `s2mu106-charger/online` → `0`, `ichgin` падает — это штатное завершение
> зарядки, а не потеря хаба; Ethernet при этом продолжает работать.

Проверка:

```sh
cat /sys/class/typec/port0/data_role /sys/class/typec/port0/power_role
cat /sys/class/power_supply/usb/online
cat /sys/class/power_supply/s2mu106-charger/online
cat /sys/class/power_supply/s2mu106-charger/current_now
dmesg | grep -iE 'PRSWAP|is_charging|ichgin' | tail
ip -br a
ethtool enx<MAC> | grep -E 'Speed|Link detected'
```

## Как это работает в ядре

Цепочка переключения роли (всё уже в дереве):

1. `usbpd-s2mu106` (Type-C PD/CC-контроллер `s2mu106`, i2c `3-003c`) видит
   подключение UFP-устройства (хаб) и сообщает в `muic_manager`.
2. `s2mu106_usbpd_otg_attach()` ставит `is_host`, `TYPEC_SOURCE`,
   `NOTIFY_EVENT_POWER_SOURCE`, включает VBUS (`power_supply/otg`).
3. `usb_notifier.c` → `mt_usb_host_connect()` → `do_host_work()` →
   `MUSB_HST_MODE` + `musb_start()` (`drivers/misc/mediatek/usb20/`).
4. MUSB (`musb-hdrc`) работает в host-режиме: перечисляет хаб и NIC, ядро
   автоматически биндит драйвер (для RTL8153 — `r8152`, встроен).

Нужные опции `.config` (все `=y`, не модули):

```
CONFIG_USB_MTK_HDRC=y, CONFIG_USB_MTK_OTG=y, CONFIG_TYPEC=y
CONFIG_USB_RTL8152=y, CONFIG_USB_RTL8150=y
CONFIG_USB_NET_AX8817X=y, CONFIG_USB_NET_AX88179_178A=y
CONFIG_USB_USBNET=y, CONFIG_USB_NET_CDCETHER=y, CONFIG_USB_NET_CDC_EEM=y,
CONFIG_USB_NET_CDC_NCM=y, CONFIG_USB_NET_CDC_MBIM=y
CONFIG_USB_NET_SMSC75XX=y, CONFIG_USB_NET_SMSC95XX=y
CONFIG_USB_STORAGE=y
CONFIG_MUIC_S2MU106=y, CONFIG_MUIC_MANAGER=y, CONFIG_MUIC_SUPPORT_PDIC=y
CONFIG_USB_NOTIFY_LAYER=y
```

Gadget в `/sys/kernel/config/usb_gadget/a41` (`acm.gs0` + `rndis.usb0`,
`CONFIG_USB_CONFIGFS=y` + `_ACM`/`_RNDIS`) остаётся настроенным и переключению
в host не мешает: MUSB сам выбирает host/device по `is_host`. При возврате
телефона к ПК (хаб отключён) gadget снова поднимает `rndis0`.

## Сетевая конфигурация

Файл `rootfs/overlay/etc/systemd/network/20-lan.network`:

```ini
[Match]
Name=eth* enx* usb*

[Network]
DHCP=yes

[DHCPv4]
RouteMetric=100
```

- Матчит и `eth0` (до переименования в `enx...`), и `enx*`, и `usb0` (если
  CDC-Ethernet/другой адаптер получит такое имя).
- Нумерация `20-...` раньше `25-usb0.network` (`Name=rndis0 usb*`), поэтому
  для `usb0` побеждает DHCP, а не статический `172.16.42.2/24`; `rndis0`
  по-прежнему остаётся на `25-usb0.network`.
- `RouteMetric=100` ниже метрики Wi-Fi (1024), поэтому при подключённом
  Ethernet интернет идёт через него, а Wi-Fi остаётся запасным маршрутом
  и не рвёт SSH-доступ.

> Примечание: `systemctl reload systemd-networkd` в этом образе **не работает** —
> `ExecReload=networkctl reload` требует системный D-Bus, которого нет.
> Для перечитывания конфига используйте `systemctl restart systemd-networkd`
> (systemd сам перезапускает сервис; DHCP-адреса выдаются те же).

DNS: `/etc/resolv.conf` в образе статический (`1.1.1.1`, `8.8.8.8`), DHCP-DNS
не применяется — этого достаточно для проверенного сценария.

## Проверка на устройстве

```sh
# роль порта и VBUS
cat /sys/class/typec/port0/data_role /sys/class/typec/port0/power_role
cat /sys/class/power_supply/otg/online

# USB-перечисление и драйвер
dmesg | grep -iE 'usb 1-1|r8152|ax88|cdc_ether'
ls -l /sys/bus/usb/devices/
readlink /sys/class/net/enx*/device/driver

# сеть
ip -br a; ip r
journalctl -u systemd-networkd -n 20 --no-pager
curl -4 -sS -o /dev/null -w '%{http_code}\n' http://deb.debian.org/
```

## Если автоматика не сработала

1. `cat /sys/class/typec/port0/{data_role,power_role}` — если всё ещё
   `device/sink`, порт не увидел UFP (кабель/хаб/контакт) либо PD-логика не
   переключила роль. Принудительно (если атрибуты доступны на запись):
   ```sh
   echo host   > /sys/class/typec/port0/data_role
   echo source > /sys/class/typec/port0/power_role
   # или:
   echo source > /sys/class/typec/port0/port_type
   ```
2. Проверить `dmesg | grep -iE 'usbpd|muic|otg|host'` и `power_supply/otg/online`.
3. Если хост-режим не стартует при связанном gadget — отвязать UDC
   (`echo '' > /sys/kernel/config/usb_gadget/a41/UDC`) и перевоткнуть хаб;
   вернуть: `echo musb-hdrc > /sys/kernel/config/usb_gadget/a41/UDC`.
4. Питание: хаб получает 5 В от OTG-буста телефона. Для одновременной зарядки
   подключайте зарядное устройство **только в PD-порт хаба** (не в DP-порт);
   телефон к ПК одновременно не подключать. Если зарядки нет — проверьте
   `power_role` (должен быть активен `sink`), `usb/online` и
   `s2mu106-charger/online`; при подключении зарядки в DP-порт swap не
   происходит.
5. Если сетевой интерфейс не сконфигурировался — `systemctl restart
   systemd-networkd` (см. примечание про reload выше) и проверить, что имя
   попадает под `eth*`/`enx*`/`usb*` в `20-lan.network`.

## Файлы

- `rootfs/overlay/etc/systemd/network/20-lan.network` — DHCP + метрика 100 для USB-Ethernet;
- `rootfs/_stage2.sh` — проверка наличия `20-lan.network` при сборке образа.
