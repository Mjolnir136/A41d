# Docker и контейнеры на A41 (ядро 4.14, cgroup v1)

> Статус на 2026-12-14: Docker **работает** на телефоне. Установлен
> `docker.io` 20.10.24 (arm64), `containerd` 1.6.20, `runc` 1.1.5.
> Проверены `hello-world`, `alpine:3.19` с bridge-сетью и выходом в интернет,
> лимиты памяти/pids/CPU и device-cgroup. Для запуска нужен параметр ядра
> `systemd.unified_cgroup_hierarchy=0` (cgroup v1), уже добавленный в
> `configs/bootimg-a41.env`.

## Проблема: cgroup v2 и eBPF-устройства на 4.14

На ядре 4.14.186 systemd по умолчанию поднимает unified cgroup v2. В v2
ограничения на устройства реализованы только через eBPF-программы
`BPF_PROG_TYPE_CGROUP_DEVICE`, а `bpf_prog_query()` и этот тип программ
появились в mainline только в **4.15**. В результате `runc` 1.1.5 при любом
создании контейнера падает:

```
bpf_prog_query(BPF_CGROUP_DEVICE) failed: invalid argument
```

Docker всегда передаёт в спецификацию контейнера deny-правило устройств
(даже без `--device`), поэтому `runc` пытается настроить device-cgroup в
cgroup v2 и падает. В `/sys/fs/cgroup/cgroup.controllers` на этом ядре только
`io memory pids` — контроллера `devices` в v2 нет. Флаги `--privileged` и
`--device-cgroup-rule` проблему не обходят.

## Решение: cgroup v1 в cmdline ядра

В cmdline добавлен параметр:

```
systemd.unified_cgroup_hierarchy=0
```

Он прописан в `configs/bootimg-a41.env` (и в диагностическом
`configs/bootimg-a41-diag.env`). После этого systemd 252 поднимает **hybrid
cgroup v1**:

- контроллеры v1 монтируются в `/sys/fs/cgroup/{devices,memory,pids,cpu,cpuacct,blkio,freezer,cpuset,...}`;
- cgroup2 остаётся смонтированным в `/sys/fs/cgroup/unified`;
- `runc` видит, что `/sys/fs/cgroup` — не cgroup2, и использует v1-менеджер:
  устройства ограничиваются обычными `devices.allow` / `devices.deny`, без eBPF.

Ядро пересобирать не нужно (в `.config` уже есть `CONFIG_CGROUP_DEVICE=y`,
`CONFIG_CPUSETS=y`, `CONFIG_MEMCG=y`, `CONFIG_CGROUP_PIDS=y` и др.) — меняется
только cmdline `boot.img`:

```bash
./scripts/pack-bootimg.sh
./scripts/flash-a41.sh --only-boot --wait
```

Проверка после загрузки:

```sh
cat /proc/cmdline | tr ' ' '\n' | grep systemd.unified_cgroup_hierarchy
mount | grep cgroup
docker info 2>&1 | grep -iE 'Cgroup Driver|Cgroup Version|Storage Driver'
# Cgroup Driver: cgroupfs
# Cgroup Version: 1
# Storage Driver: overlay2
```

## Установка Docker на телефон

В публичный `out/rootfs.img` пакет `docker.io` не входит (образ остаётся
минимальным); на рабочем телефоне он установлен вручную:

```bash
apt-get update
apt-get install -y docker.io
# На ядре 4.14 Docker с iptables-nft не стартует — переключаем на legacy
update-alternatives --set iptables  /usr/sbin/iptables-legacy
update-alternatives --set ip6tables /usr/sbin/ip6tables-legacy
systemctl enable --now docker
```

После установки/перепрошивки rootfs повторите эти команды (или поставьте пакет
`docker.io` в свой образ). `docker.io` тянет `containerd` и `runc` версий из
Debian 12 bookworm.

## Что проверено

```sh
docker run --rm hello-world
# Hello from Docker! (arm64v8)

docker run --rm alpine:3.19 sh -c 'ip -4 addr show eth0; \
  wget -qO- --timeout=10 http://deb.debian.org/ | head -c 120'
# eth0 172.17.0.2/16, ответ Debian mirror (HTTP 200 / HTML)
```

- **bridge-сеть:** `docker0` `172.17.0.1/16`, контейнер получает `172.17.0.2/16`,
  NAT через `iptables-legacy` (`iptables -t nat -L -n` содержит цепочку `DOCKER`),
  выход в интернет из контейнера работает;
- **лимиты cgroup v1:** `--memory=64m --memory-swap=64m --pids-limit=32 --cpus=0.5`
  → внутри контейнера `memory.limit_in_bytes=67108864`, `pids.max=32`,
  `cpu.cfs_quota_us=50000`;
- **device-cgroup реально применяется:** `mknod /dev/kmsg c 1 11` в контейнере
  создаёт узел, но открытие `/dev/kmsg` даёт `Operation not permitted`
  (в v1 это делает `devices.deny`, а не пропущенный eBPF-шаг);
- **автозапуск:** `systemctl is-enabled docker` → `enabled`;
- **после перезагрузки** с новым `boot.img` Docker поднимается сам;
  `systemctl --failed` пуст.

## Важно

- Если прошить старый `boot.img` без `systemd.unified_cgroup_hierarchy=0`,
  Docker снова начнёт падать с `bpf_prog_query(BPF_CGROUP_DEVICE) failed:
  invalid argument`. Параметр должен оставаться в cmdline.
- Не включайте обратно unified cgroup v2 (`systemd.unified_cgroup_hierarchy=1`)
  на этом ядре: контроллера устройств в v2 здесь нет.
- `docker info` показывает `Cgroup Driver: cgroupfs` — для cgroup v1 это
  штатный режим Docker 20.10; systemd-драйвер не требуется.
- Swap отсутствует; лимиты памяти работают в пределах 3.6 ГиБ RAM.
- Rootfs на телефоне после ручной установки содержит `docker.io`; в
  пересобранном с нуля `out/rootfs.img` его нужно ставить заново (см. выше).

## Рабочая конфигурация Docker (2026-12-15)

После прошивки публичного образа Docker по инструкции выше ставится заново
(в сам образ он не входит); на нём запускается FlareSolverr для Telegram-бота
TorrentAssistant (репозиторий `~/Documents/Torrent`, перенос с Raspberry Pi
описан в его `README.md`):

- `/etc/docker/daemon.json` — только лимиты логов (`json-file`, `max-size=10m`,
  `max-file=3`, см. `docs/11-storage.md`); `data-root` оставлен в `/var/lib/docker`
  (свободно ~46 ГБ, после `docker.io` и образа занято ~2.5 ГБ);
- контейнер `flaresolverr` из образа
  `ghcr.io/flaresolverr/flaresolverr@sha256:c80ae007…` (тот же, что был на
  Raspberry Pi): `--restart unless-stopped`, `-p 127.0.0.1:8191:8191`,
  `--shm-size=256m`, `LOG_LEVEL=info`, `TEST_URL=https://rutracker.org/forum/index.php`;
  Chromium 152 проходит тест к `rutracker.org` (`Test successful!`);
- `docker info`: `Cgroup Version: 1`, `Cgroup Driver: cgroupfs`,
  `Storage Driver: overlay2`, `Logging Driver: json-file`;
- после перезагрузки телефона `docker` и контейнер поднимаются сами
  (`restart=unless-stopped`), рядом стартуют `torrentassistant-bot`,
  `a41-screeninfo` и `a41-upsd`.

## Ресурс eMMC

Docker — один из самых активных писателей на флеш после журнала: слои
`overlay2`, логи контейнеров и образы лежат в `/var/lib/docker` (общие меры
для eMMC — в `docs/11-storage.md`). Рекомендации:

- по возможности вынести `data-root` на внешний USB-накопитель (в
  `/etc/docker/daemon.json`: `{"data-root": "/mnt/usb/docker"}`) или на tmpfs,
  если данные контейнеров не нужно сохранять;
- ограничить логи контейнеров, чтобы они не росли без предела:
  ```json
  {
    "log-driver": "json-file",
    "log-opts": { "max-size": "10m", "max-file": "3" }
  }
  ```
- не делать лишних `docker pull` и пересборок образов — каждая операция пишет
  новые слои на eMMC.

