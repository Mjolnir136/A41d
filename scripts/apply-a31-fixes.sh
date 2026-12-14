#!/usr/bin/env bash
# Применяет фиксы сборки 4.14 из порта A31 (docs/kernel.md).
# Идемпотентно: повторный запуск ничего не ломает.
set -euo pipefail
cd "$(dirname "$0")/../kernel-src"

say() { echo "[fixes] $*"; }

# 1) compiler-gcc.h: убрать принудительный always_inline (modern GCC иначе падает)
if grep -q 'always_inline, unused' include/linux/compiler-gcc.h; then
    sed -i 's/always_inline, unused/unused/' include/linux/compiler-gcc.h
    say "compiler-gcc.h: всегда-inline смягчён"
else
    say "compiler-gcc.h: уже исправлен"
fi

# 2) Samsung-овский prebuilt dtc_overlay → собственный $(DTC)
if grep -q 'scripts/dtc/dtc_overlay' scripts/Makefile.lib; then
    sed -i 's,$(srctree)/scripts/dtc/dtc_overlay,$(DTC),g' scripts/Makefile.lib
    say "Makefile.lib: dtc_overlay → \$(DTC)"
else
    say "Makefile.lib: уже исправлен"
fi

# 3) connsys: fragment size 1000 → 256 (иначе WiFi не поднимается на MT6768)
WMT=drivers/misc/mediatek/connectivity/wmt_drv/common_main/core/wmt_ic_soc.c
if [ -f "$WMT" ] && grep -q '#define DEFAULT_PATCH_FRAG_SIZE (1000)' "$WMT"; then
    sed -i 's/#define DEFAULT_PATCH_FRAG_SIZE (1000)/#define DEFAULT_PATCH_FRAG_SIZE (256)/' "$WMT"
    say "wmt_ic_soc.c: connsys fragment 1000 → 256"
else
    say "wmt_ic_soc.c: уже исправлен или файл отсутствует"
fi

# 4) IST4050: VLA с инициализатором (modern GCC это запрещает)
IST=drivers/input/touchscreen/imagis/ist4050/ist40xx_sec.c
if [ -f "$IST" ] && grep -q 'char buff\[msg_len\] = {0, };' "$IST"; then
    sed -i 's/char buff\[msg_len\] = {0, };/char buff[128] = {0, };/' "$IST"
    say "ist40xx_sec.c: VLA → buff[128]"
else
    say "ist40xx_sec.c: уже исправлен или файл отсутствует"
fi

# 5) helio-dvfsrc-ipi.h: угловые скобки не находят локальный заголовок
IPI=drivers/devfreq/helio-dvfsrc-ipi.c
if [ -f "$IPI" ] && grep -q '#include <helio-dvfsrc-ipi.h>' "$IPI"; then
    sed -i 's|#include <helio-dvfsrc-ipi.h>|#include "helio-dvfsrc-ipi.h"|' "$IPI"
    say "helio-dvfsrc-ipi.c: <...> → \"...\""
else
    say "helio-dvfsrc-ipi.c: уже исправлен"
fi

# 6) MTK-подкаталоги форсируют -Werror; современный GCC строже — снимаем форс
mapfile -t MKFILES < <(grep -rl -- '-Werror' --include=Makefile --include=Kbuild \
    drivers sound net fs mm kernel block security init ipc lib arch 2>/dev/null || true)
if [ ${#MKFILES[@]} -gt 0 ]; then
    sed -i 's/-Werror\b/-Wno-error/g' "${MKFILES[@]}"
    say "Makefile: -Werror → -Wno-error в ${#MKFILES[@]} файлах"
else
    say "Makefile: -Werror уже снят"
fi

# 7) drivers/devfreq: подкаталогам v1/v2 нужен -I на свой же каталог (v3/v4 так и делают)
DVF=drivers/devfreq/Makefile
if [ -f "$DVF" ] && ! grep -q '^ccflags-y += -I$(srctree)/drivers/devfreq' "$DVF"; then
    sed -i '1i ccflags-y += -I$(srctree)/drivers/devfreq\n' "$DVF"
    say "drivers/devfreq/Makefile: добавлен -I\$(srctree)/drivers/devfreq"
else
    say "drivers/devfreq/Makefile: уже исправлен"
fi

# 8) верхний Makefile: глобальные -Werror=* (strict-prototypes, implicit-int, ...)
#    Вендорский код 4.14 полон K&R-объявлений — GCC 11 на них падает.
if grep -q -- '-Werror=strict-prototypes' Makefile; then
    sed -i 's/-Werror=/-Wno-error=/g' Makefile
    say "Makefile: глобальные -Werror=* → -Wno-error=*"
else
    say "Makefile: глобальные -Werror уже сняты"
fi

# 9) drivers/tty/vt/selection.c: Samsung продублировал set_selection()
#    (срабатывает только при включённом CONFIG_VT, т.е. именно в нашей сборке)
SEL=drivers/tty/vt/selection.c
if [ -f "$SEL" ] && [ "$(grep -c '^int set_selection(' "$SEL")" -gt 1 ]; then
    sed -i '/^int set_selection(const struct tiocl_selection __user \*v,$/,/^}$/d' "$SEL"
    say "selection.c: удалён дубликат set_selection()"
else
    say "selection.c: дубликата нет"
fi

say "готово"
