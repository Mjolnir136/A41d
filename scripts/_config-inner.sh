#!/usr/bin/env bash
# Внутренний скрипт: выполняется ВНУТРИ контейнера a41-builder.
# База: arch/arm64/configs/a41_defconfig (родной LineageOS-конфиг A41).
# Поверх: configs/a41-fragment.config, затем olddefconfig.
set -euo pipefail
cd /work/kernel-src

echo "=== база: a41_defconfig ==="
make ARCH=arm64 a41_defconfig

apply_line() {
    local line="$1"
    [[ -z "${line// /}" ]] && return 0

    if [[ "$line" =~ ^#\ (CONFIG_[A-Za-z0-9_]+)\ is\ not\ set$ ]]; then
        scripts/config --file .config --disable "${BASH_REMATCH[1]}" || true
        return 0
    fi

    [[ "$line" == \#* ]] && return 0

    local key="${line%%=*}"
    local val="${line#*=}"
    [[ "$key" == "$line" ]] && return 0

    case "$val" in
        y)          scripts/config --file .config --enable  "$key" || true ;;
        n)          scripts/config --file .config --disable "$key" || true ;;
        m)          scripts/config --file .config --module  "$key" || true ;;
        \"*\")      scripts/config --file .config --set-str "$key" "${val//\"/}" || true ;;
        *)          scripts/config --file .config --set-val "$key" "$val" || true ;;
    esac
}

echo "=== применяю фрагмент ==="
while IFS= read -r line; do apply_line "$line"; done < /work/configs/a41-fragment.config

make ARCH=arm64 olddefconfig

cp .config /work/configs/a41-target.config
cp .config /work/out/config.a41-target

echo
echo "=== ключевые опции целевого конфига ==="
for k in DEVTMPFS DEVTMPFS_MOUNT VT FRAMEBUFFER_CONSOLE CIFS NFS_FS NFSD \
         SQUASHFS USER_NS IPC_NS CGROUP_DEVICE CGROUP_PIDS BLK_CGROUP \
         CGROUP_NET_PRIO NF_TABLES MACVLAN IPVLAN VXLAN \
         USB_CONFIGFS_ACM USB_CONFIGFS_ECM USB_CONFIGFS_RNDIS SECCOMP_FILTER POSIX_MQUEUE \
         BATTERY_SAMSUNG STORE_MODE; do
    if   grep -q "^CONFIG_${k}=y" .config; then printf '  %-22s = y\n' "$k"
    elif grep -q "^CONFIG_${k}=m" .config; then printf '  %-22s = m\n' "$k"
    else printf '  %-22s = НЕТ\n' "$k"; fi
done

echo
echo "=== отключено (как у A31) ==="
for k in IKHEADERS COMPAT_VDSO; do
    if grep -q "^CONFIG_${k}=y" .config; then printf '  %-22s = y (не отключилось!)\n' "$k"
    else printf '  %-22s = off\n' "$k"; fi
done

echo
echo "OK: configs/a41-target.config ($(grep -c '^CONFIG_' .config) активных символов)"
