#!/bin/sh
# a41-screen.sh — экран A41: включить/выключить/переключить.
#
# Дисплей гасится штатным fb_blank: `echo 4 > /sys/class/graphics/fb0/blank`
# (mtkfb_blank → mtkfb_early_suspend; обратно 0 → mtkfb_late_resume).
# Прочитать состояние нельзя: show_blank() в этом ядре пропатчен и всегда пуст,
# поэтому текущее состояние храним сами в /run/a41-screen.state (tmpfs; при
# загрузке экран включается, но a41-screen.service сразу гасит его снова).
#
# Яркость: индекс 0..255 шкалы панели (255 = 100%, 256..365 — HBM-буст).
# DIM — яркость, которую ставим при загрузке и при включении (64 ≈ 25%).
#
#   a41-screen.sh on|off|toggle|state|boot
#
# Вызывается из a41-powerkey.pl (короткое нажатие Power → toggle) и
# a41-screen.service (boot: яркость + погасить).
set -u
STATE=/run/a41-screen.state
FB=/sys/class/graphics/fb0/blank
BL=/sys/class/backlight/panel/brightness
DIM=64

set_brightness() {
    [ -w "$BL" ] && echo "$DIM" > "$BL"
}

screen_on() {
    [ -w "$FB" ] && echo 0 > "$FB"
    set_brightness        # панель уже проснулась — яркость применится сразу
    echo on > "$STATE"
    echo "экран включён (яркость $DIM)"
}

screen_off() {
    [ -w "$FB" ] && echo 4 > "$FB"
    echo off > "$STATE"
    echo 'экран выключен'
}

case "${1:-state}" in
    on)  screen_on ;;
    off) screen_off ;;
    toggle)
        if [ "$(cat "$STATE" 2>/dev/null || echo on)" = on ]; then
            screen_off
        else
            screen_on
        fi
        ;;
    boot)
        set_brightness
        screen_off
        ;;
    state)
        cat "$STATE" 2>/dev/null || echo on
        ;;
    *)
        echo "использование: $0 on|off|toggle|state|boot" >&2
        exit 2
        ;;
esac
