#!/usr/bin/perl
# a41-wmt-launcher.pl — userspace-часть WMT-стека для MT6768 (SOC/BTIF).
#
# Заменяет android-бинарник /vendor/bin/wmt_launcher. Ядро (wmt_drv) во время
# power-on спрашивает у userspace через /dev/stpwmt:
#   1) "srh_rom_patch" — имена ROM-патчей и их смещения в EMI (до 6 с ожидания);
#      ответ: ioctl(WMT_IOCTL_SET_ROM_PATCH_INFO) на каждый тип + write("ok");
#   2) "srh_patch" — MCU-патч, который ядро потом льёт в чип по STP (PDA);
#      ответ: WMT_IOCTL_SET_PATCH_NUM + WMT_IOCTL_SET_PATCH_INFO + write("ok").
# Без этого mtk_wcn_soc_rom_patch_dwn() падает с "wait signal timeout", power-on
# CONSYS отменяется (CPU остаётся в reset) и Wi-Fi включить нельзя.
#
# Смещения EMI берутся из заголовков файлов: байты [24]=0x11 (флаг),
# [25]=offset>>8, [26]=offset>>16 (у всех файлов offset кратен 256):
#   soc1_0_ram_mcu_1a_1_hdr.bin    0x000000
#   soc1_0_ram_bt_1a_1_hdr.bin     0x080000
#   soc1_0_ram_wifi_1a_1_hdr.bin   0x140000
#   soc1_0_patch_mcu_1a_1_hdr.bin  0x01c000
#
#   perl a41-wmt-launcher.pl --daemon     # запустить и держать /dev/stpwmt
#   perl a41-wmt-launcher.pl --no-patch   # диагностика: не отдавать MCU-патч
#   perl a41-wmt-launcher.pl --help
use strict;
use warnings;

$| = 1;

my $SYS_IOCTL = 29;    # aarch64

# _IOW(0xa0, N, ...) / _IOR('w', N, int)
my $IOC_SET_STP_MODE   = 0x4004a005;    # WMT_IOCTL_SET_STP_MODE
my $IOC_TELL_CHIPID    = 0x4004a017;    # WMT_IOCTL_WMT_TELL_CHIPID
my $IOC_SET_PATCH_NUM  = 0x4004a00e;    # WMT_IOCTL_SET_PATCH_NUM
my $IOC_SET_PATCH_INFO = 0x4008a00f;    # WMT_IOCTL_SET_PATCH_INFO
my $IOC_SET_ROM_PATCH  = 0x4008a01f;    # WMT_IOCTL_SET_ROM_PATCH_INFO
my $IOC_GET_SOC_CHIPID = 0x80047703;    # COMBO_IOCTL_GET_SOC_CHIP_ID
my $IOC_DO_MODULE_INIT = 0x80047704;    # COMBO_IOCTL_DO_MODULE_INIT
my $IOC_MODULE_CLEANUP = 0x80047705;    # COMBO_IOCTL_MODULE_CLEANUP

# WMTDRV_TYPE_* (wmt_exp.h)
my %TYPE = (BT => 0, FM => 1, GPS => 2, WIFI => 3, WMT => 4);

# MCU-патч ("patch" в терминах драйвера): грузится через PDA по STP.
# Файл — soc1_0_patch_mcu_1a_1_hdr.bin (25 КБ). Адрес в пространстве MCU
# вычисляется из заголовка (смещение 24) так же, как в стоковом wmt_launcher:
# 4 байта с ОБНУЛЁННЫМ младшим байтом (младший байт = patch_num<<4|patch_seq).
# Для soc1_0_patch_mcu байты 11 c0 01 00 -> 0x0001c000 (EMI-offset без базы).
# Сырые 4 байта (0x0001c011) передавать НЕЛЬЗЯ — MCU зависает и не отвечает
# даже на "wmt reset". См. docs/06-wifi.md, раздел «РЕШЕНИЕ».
my $MCU_PATCH_FILE = $ENV{A41_WMT_PATCH_FILE} || 'soc1_0_patch_mcu_1a_1_hdr.bin';

sub mcu_patch_info {
    my $name = $MCU_PATCH_FILE;
    my $addr;
    if (defined $ENV{A41_WMT_PATCH_ADDR}) {
        $addr = hex($ENV{A41_WMT_PATCH_ADDR});
    } elsif ($ENV{A41_WMT_PATCH_FROM_HDR}) {
        # Диагностика: сырые 4 байта заголовка (для patch_mcu = 0x0001c011).
        # Ядро кладёт их в WMT_PATCH_PDA_CFG_CMD[5..8] как 32-битный адрес,
        # поэтому 0x1c011 уводит запись в мусор и MCU перестаёт отвечать.
        my $path = "/lib/firmware/$name";
        open(my $fh, '<', $path) or die "open $path: $!\n";
        binmode($fh);
        my $hdr = '';
        read($fh, $hdr, 28) == 28 or die "short read $path\n";
        close($fh);
        $addr = unpack('V', substr($hdr, 24, 4));
    } else {
        # Как стоковый /vendor/bin/wmt_launcher (разобрано по дизасму):
        # адрес PDA = 4 байта заголовка со смещения 24 с ОБНУЛЁННЫМ младшим
        # байтом. Младший байт хранит patch_num<<4 | patch_seq, старшие три —
        # сам адрес (launcher_set_patch_info делает `strb wzr,[sp,#4]`).
        # Для soc1_0_patch_mcu байты 24..27 = 11 c0 01 00 -> 0x0001c000.
        # ВАЖНО: это адрес в пространстве MCU (EMI со смещения 0), БЕЗ базы
        # 0xf0000000 — ровно как offset в EMI, куда кладётся образ ram_mcu.
        my $path = "/lib/firmware/$name";
        open(my $fh, '<', $path) or die "open $path: $!\n";
        binmode($fh);
        my $hdr = '';
        read($fh, $hdr, 28) == 28 or die "short read $path\n";
        close($fh);
        $addr = unpack('V', substr($hdr, 24, 4)) & 0xFFFFFF00;
    }
    return [$name, $addr];
}

# Файлы патчей: WMTDRV type => [имя в /lib/firmware, смещение в EMI]
# Смещения взяты из заголовков файлов (байты 25..26 = offset>>8, offset>>16).
my %PATCH = (
    $TYPE{BT}   => ['soc1_0_ram_bt_1a_1_hdr.bin',    0x080000],
    $TYPE{FM}   => ['soc1_0_patch_mcu_1a_1_hdr.bin', 0x01c000],
    $TYPE{WIFI} => ['soc1_0_ram_wifi_1a_1_hdr.bin',  0x140000],
    $TYPE{WMT}  => ['soc1_0_ram_mcu_1a_1_hdr.bin',   0x000000],
);

# Диагностика: patch_mcu@0x1c000 (25 КБ) заходит за 0x80000 и затирает начало
# ram_bt. A41_WMT_NO_FM=1 убирает FM-патч из списка EMI-патчей.
delete $PATCH{$TYPE{FM}} if $ENV{A41_WMT_NO_FM};

if (grep { $_ eq '--help' } @ARGV) {
    print <<"EOT";
$0 — userspace-часть WMT (srh_rom_patch) для MT6768.

  --daemon        открыть /dev/stpwmt, задать BTIF-режим и обслуживать
                  запросы ядра (этот режим нужен для включения Wi-Fi)
  --init-only     только module init + STP mode (без обслуживания команд)
  --help          эта справка
EOT
    exit 0;
}

sub do_ioctl { my ($fd, $cmd, $arg) = @_; $! = 0; return syscall($SYS_IOCTL, $fd, $cmd, $arg); }

sub wmt_detect_init {
    open(my $fh, '+<', '/dev/wmtdetect') or do {
        print "open /dev/wmtdetect: $!\n";
        return 0;
    };
    my $fd = fileno($fh);
    my $chip = do_ioctl($fd, $IOC_GET_SOC_CHIPID, 0);
    printf("soc chip id: %d (0x%x)%s\n", $chip, $chip & 0xffffffff,
           $chip == -1 ? " err: $!" : '');
    $chip = 0x6768 if $chip <= 0;
    my $rc = do_ioctl($fd, $IOC_MODULE_CLEANUP, 0);
    print "MODULE_CLEANUP -> $rc", ($rc == -1 ? " err: $!" : ''), "\n";
    $rc = do_ioctl($fd, $IOC_DO_MODULE_INIT, $chip);
    print "DO_MODULE_INIT(0x", sprintf('%x', $chip), ") -> $rc",
          ($rc == -1 ? " err: $!" : ''), "\n";
    close($fh);
    return $chip;
}

sub set_rom_patch_info {
    my ($fd, $type, $name, $off) = @_;
    my $a = pack('C4', $off & 0xff, ($off >> 8) & 0xff, ($off >> 16) & 0xff, 0);
    my $buf = pack('L', $type) . $a . pack('a256', $name);
    my $rc = do_ioctl($fd, $IOC_SET_ROM_PATCH, $buf);
    printf("  ROM patch type=%d %-32s emi=0x%06x -> %d%s\n",
           $type, $name, $off, $rc, $rc == -1 ? " err: $!" : '');
}

sub set_patch_info {
    my ($fd, $seq, $name, $addr) = @_;
    my $a = pack('C4', $addr & 0xff, ($addr >> 8) & 0xff,
                 ($addr >> 16) & 0xff, ($addr >> 24) & 0xff);
    my $buf = pack('L', $seq) . $a . pack('a256', $name);
    my $rc = do_ioctl($fd, $IOC_SET_PATCH_INFO, $buf);
    printf("  MCU patch seq=%d %-32s addr=0x%08x -> %d%s\n",
           $seq, $name, $addr, $rc, $rc == -1 ? " err: $!" : '');
}

my $init_only = grep { $_ eq '--init-only' } @ARGV;
my $daemon    = grep { $_ eq '--daemon' } @ARGV;
my $no_patch  = grep { $_ eq '--no-patch' } @ARGV;    # не отдавать MCU-патч (диагностика)

# Без firmware CONSYS wmt_detect_init() уводит ядро в request_firmware() для
# WMT_SOC.cfg; при ошибке WMT_init() вызывает wmt_lib_deinit() для ещё не
# инициализированного стека (в старом ядре это warning + Oops в
# unregister_syscore_ops и зависший shutdown). В публичном образе firmware нет —
# честно выходим, как a41-wifi-up.sh (docs/06-wifi.md, docs/07-power.md).
my @FW_NEEDED = qw(
    WMT_SOC.cfg
    WIFI_RAM_CODE_soc1_0_1a_1.bin
    soc1_0_ram_mcu_1a_1_hdr.bin
    soc1_0_patch_mcu_1a_1_hdr.bin
    soc1_0_ram_bt_1a_1_hdr.bin
    soc1_0_ram_wifi_1a_1_hdr.bin
);
my @fw_missing = grep { !-f "/lib/firmware/$_" } @FW_NEEDED;
if (@fw_missing) {
    print "a41-wmt-launcher: нет firmware CONSYS в /lib/firmware (",
          join(', ', @fw_missing),
          ") — WMT не запускаю (docs/06-wifi.md)\n";
    exit 0;
}

my $chip = wmt_detect_init() || 0x6768;

open(my $w, '+<', '/dev/stpwmt') or die "open /dev/stpwmt: $!\n";
my $fd = fileno($w);

my $rc = do_ioctl($fd, $IOC_TELL_CHIPID, $chip);
print "TELL_CHIPID(0x", sprintf('%x', $chip), ") -> $rc",
      ($rc == -1 ? " err: $!" : ''), "\n";

$rc = do_ioctl($fd, $IOC_SET_STP_MODE, 0x23);    # STP_BTIF_FULL | FM_COMM<<4
print "SET_STP_MODE(0x23) -> $rc", ($rc == -1 ? " err: $!" : ''), "\n";

if (!$no_patch) {
    $rc = do_ioctl($fd, $IOC_SET_PATCH_NUM, 1);
    print "SET_PATCH_NUM(1) -> $rc", ($rc == -1 ? " err: $!" : ''), "\n";
}

if ($init_only || !$daemon) {
    print "init done, команды ядра не обслуживаю (нужен --daemon)\n";
    exit 0;
}

print "жду команды ядра на /dev/stpwmt...\n";
my $rin = '';
while (1) {
    vec($rin, $fd, 1) = 1;
    my $n = select(my $rout = $rin, undef, undef, 30);
    if (!defined $n) {
        print "select: $!\n" and next;
    }
    next if $n == 0;

    my $cmd = '';
    my $got = sysread($w, $cmd, 256);
    if (!defined $got) {
        print "read: $!\n";
        next;
    }
    next if $got == 0;
    $cmd =~ s/\0.*//s;
    print "команда ядра: '$cmd'\n";

    my $resp = 'ok';
    if ($cmd eq 'srh_rom_patch') {
        for my $t (sort { $a <=> $b } keys %PATCH) {
            my ($name, $off) = @{ $PATCH{$t} };
            set_rom_patch_info($fd, $t, $name, $off);
        }
    } elsif ($cmd eq 'srh_patch') {
        if (!$no_patch) {
            # SET_PATCH_NUM допустим только один раз за жизнь модуля; если
            # ядро его уже приняло, ioctl вернёт EPERM — это нормально.
            my $nr = do_ioctl($fd, $IOC_SET_PATCH_NUM, 1);
            print "  SET_PATCH_NUM(1) -> $nr", ($nr == -1 ? " err: $!" : ''), "\n";
            my ($name, $addr) = @{ mcu_patch_info() };
            set_patch_info($fd, 1, $name, $addr);
        }
    } elsif ($cmd ne 'open_stp' && $cmd ne 'close_stp') {
        print "  неизвестная команда, отвечаю 'ok'\n";
    }
    my $wr = syswrite($w, $resp, length($resp));
    print "  ответ '$resp' -> ", (defined $wr ? $wr : 'fail'), "\n";
}
