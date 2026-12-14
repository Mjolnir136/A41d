#!/usr/bin/perl
# Диагностика/запуск WMT-стека (Wi-Fi/BT/GPS) из userspace.
#
# В Android это делает /vendor/bin/wmt_loader:
#   1) открывает /dev/wmtdetect и дергает ioctl(COMBO_IOCTL_DO_MODULE_INIT, chip_id)
#      — только после этого ядро создаёт /dev/stpwmt|stpbt, регистрирует
#      platform_driver "mtk_wmt" (питание/клоки CONSYS) и вызывает init
#      драйвера WLAN (mtk_wcn_wlan_gen4_init);
#   2) открывает /dev/stpwmt и дергает ioctl(WMT_IOCTL_SET_STP_MODE, conf),
#      сообщая ядру тип HIF. Для SOC (6768) это BTIF + FM.
#
#   perl /tmp/wmtbringup.pl              # init + SET_STP_MODE
#   perl /tmp/wmtbringup.pl --wifi-on    # ... и сразу включить Wi-Fi (echo 1 > /dev/wmtWifi)
#   perl /tmp/wmtbringup.pl --status     # ничего не делать, только показать состояние
#
# Значения ioctl посчитаны по _IOR/_IOW:
#   COMBO_IOCTL_GET_SOC_CHIP_ID = _IOR('w', 3, int) = 0x80047703
#   COMBO_IOCTL_DO_MODULE_INIT  = _IOR('w', 4, int) = 0x80047704
#   COMBO_IOCTL_MODULE_CLEANUP  = _IOR('w', 5, int) = 0x80047705
#   WMT_IOCTL_SET_STP_MODE      = _IOW(0xa0, 5, int) = 0x4004a005
#
# MODULE_CLEANUP обязателен: при загрузке ядра wmt_detect_driver_init()
# регистрирует SDIO-драйвер "mtk_sdio_client" (детект внешнего чипа), а
# hif_sdio_init() в основном стеке регистрирует драйвер с тем же именем.
# Без cleanup DO_MODULE_INIT возвращает -EBUSY и стек остаётся недособранным
# (нет /dev/stpbt, /dev/wmtWifi, WLAN-драйвер не инициализирован).
#
# SET_STP_MODE обязателен: без него wmt_core_stp_init() падает с
# "no hif info!" и Wi-Fi не включается (чип не получает ни одной команды).
use strict;
use warnings;

$| = 1;    # без этого вывод буферизуется и в журнале виден только в конце

my $IOC_GET_SOC_CHIP_ID = 0x80047703;
my $IOC_DO_MODULE_INIT  = 0x80047704;
my $IOC_MODULE_CLEANUP  = 0x80047705;
my $IOC_SET_STP_MODE    = 0x4004a005;
my $SYS_IOCTL = 29;    # aarch64

# Низкие 4 бита — тип STP (wmt_dev.h), биты 4..7 — FM (wmt_core.h):
# STP_BTIF_FULL=0x3, WMT_FM_COMM=2, WMT_FM_I2C=1.
my @STP_CONF = map { 0x03 | ($_ << 4) } (2, 1);

my $status_only = grep { $_ eq '--status' } @ARGV;
my $wifi_on     = grep { $_ eq '--wifi-on' } @ARGV;

sub show {
    for my $p (qw(/dev/wmtdetect /dev/stpwmt /dev/stpbt /dev/stpgps /dev/stpfm /dev/wmtWifi)) {
        printf("  %-14s %s\n", $p, (-e $p ? 'есть' : 'нет'));
    }
    my @drv = grep { m{/(wmt|wlan|consys|conn\w*)$} } glob('/sys/bus/platform/drivers/*');
    print '  platform drivers: ', (@drv ? join(' ', map { (split m{/})[-1] } @drv) : 'нет'), "\n";
    my @net = map { (split m{/})[-1] } glob('/sys/class/net/*');
    print '  net: ', join(' ', @net), "\n";
    print '  wlan0: ', (-e '/sys/class/net/wlan0' ? 'есть' : 'нет'), "\n";
    print "  dmesg WMT: ", scalar(`dmesg | grep -ac -E 'WMT|WCN-MOD|WLAN-MOD'`), " строк\n";
}

print "== состояние до\n";
show();
exit 0 if $status_only;

open(my $fh, '+<', '/dev/wmtdetect') or die "open /dev/wmtdetect: $!\n";
my $fd = fileno($fh);

$! = 0;
my $chip = syscall($SYS_IOCTL, $fd, $IOC_GET_SOC_CHIP_ID, 0);
printf("soc chip id: %d (0x%x)%s\n", $chip, $chip & 0xffffffff,
       $chip == -1 ? " ошибка: $!" : '');
if ($chip == -1 || $chip <= 0) {
    print "  ! ID не прочитан, продолжаю с 0x6768\n";
    $chip = 0x6768;
}

$! = 0;
my $rc = syscall($SYS_IOCTL, $fd, $IOC_MODULE_CLEANUP, 0);
print "MODULE_CLEANUP -> $rc", ($rc == -1 ? " ошибка: $!" : ''), "\n";

$! = 0;
$rc = syscall($SYS_IOCTL, $fd, $IOC_DO_MODULE_INIT, $chip);
print "DO_MODULE_INIT(chip=0x", sprintf('%x', $chip), ") -> $rc",
      ($rc == -1 ? " ошибка: $!" : ''), "\n";
close($fh);

# Дальше — то, что делает вторая половина wmt_loader.
if (-e '/dev/stpwmt') {
    if (open(my $w, '+<', '/dev/stpwmt')) {
        for my $arg (@STP_CONF) {
            $! = 0;
            $rc = syscall($SYS_IOCTL, fileno($w), $IOC_SET_STP_MODE, $arg);
            printf("SET_STP_MODE(0x%x) -> %d%s\n", $arg, $rc,
                   $rc == -1 ? " ошибка: $!" : '');
            last if $rc == 0;
        }
        close($w);
    } else {
        print "open /dev/stpwmt: $!\n";
    }
} else {
    print "нет /dev/stpwmt — DO_MODULE_INIT не сработал\n";
}

if ($wifi_on) {
    if (open(my $wf, '>', '/dev/wmtWifi')) {
        my $n = syswrite($wf, '1', 1);
        print 'Wi-Fi on: записано ', (defined $n ? $n : 0), " байт\n";
        close($wf);
        for (1 .. 20) {
            last if -e '/sys/class/net/wlan0';
            select(undef, undef, undef, 0.25);
        }
        print '  wlan0: ', (-e '/sys/class/net/wlan0' ? 'есть' : 'НЕТ'), "\n";
    } else {
        print "open /dev/wmtWifi: $!\n";
    }
}

print "== состояние после\n";
show();
