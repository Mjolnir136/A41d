#!/usr/bin/perl
# a41-screeninfo.pl — полезные строки на экран A41 (через текст консоли ядра).
#
# Экран рисует драйвер a41_screenlog: он показывает текст консоли ядра
# (docs/02-kernel.md). Демон печатает в /dev/kmsg короткие строки, и они
# появляются на экране тем же путём, что и лог загрузки:
#
#   a41: net wlan0 up 192.168.1.57   линк поднялся, IPv4 получен
#   a41: net wlan0 up no-ip          линк есть, адреса ещё нет (ассоциация/DHCP)
#   a41: net wlan0 ip 192.168.1.57   адрес появился/сменился позже
#   a41: net wlan0 ip none           адрес снят, линк остался
#   a41: net wlan0 down              линк опустился
#   a41: net rndis0 gone             интерфейса больше нет (гаджет отвязали)
#   a41: bat 94% Not charging 27.1C  заряд, режим, температура — раз в
#                                    --bat-interval и сразу при смене режима
#
# Почему пишем с уровнем <2> (KERN_CRIT): в рабочем cmdline loglevel=3, т.е.
# console_loglevel=3, и до консоли (экрана) доходят только приоритеты 0..2;
# всё, что 3 и выше (pr_info вендорских драйверов), отфильтровано. Глобально
# поднимать loglevel нельзя — экран заполнит спам MTK-драйверов. Приём тот же,
# что у initramfs (docs/02-kernel.md, v14: msg() с префиксом <2>).
#
# Почему строки короткие и только латиницей: sl_write() в a41_screenlog рисует
# символы 0x20..0x7e (UTF-8 кириллицу отбрасывает) и переносит строку на 67-м
# символе, а printk добавляет префикс "[ время]  (cpu)[pid:comm]" (~30
# символов). На сам текст остаётся ~33 символа.
#
# Демон только читает sysfs и вывод iproute2; ничего не пишет на диск и не
# вмешивается в зарядку (это делает a41-upsd).
use strict;
use warnings;
use POSIX qw(strftime);

my %opt = (
    sysfs        => '/sys/class/power_supply/battery',
    kmsg         => '/dev/kmsg',
    poll         => 5,
    bat_interval => 300,
    ip           => -x '/usr/sbin/ip' ? '/usr/sbin/ip'
                  : -x '/sbin/ip'     ? '/sbin/ip' : 'ip',
    once         => 0,
    dry          => 0,
    verbose      => 0,
);

sub usage {
    print <<'EOF';
a41-screeninfo — строки состояния (сеть, батарея) на экран A41 через /dev/kmsg

Использование: a41-screeninfo.pl [--bat-interval SEC] [--poll SEC]
                                 [--sysfs DIR] [--kmsg FILE] [--ip PATH]
                                 [--once] [--dry-run] [--verbose]

  --bat-interval SEC  период строки батареи, с (по умолчанию 300; 0 — только
                      при смене режима заряда)
  --poll SEC          период опроса сети, с (по умолчанию 5)
  --sysfs DIR         каталог battery в sysfs (по умолчанию
                      /sys/class/power_supply/battery)
  --kmsg FILE         файл ядерного лога (по умолчанию /dev/kmsg)
  --ip PATH           путь к iproute2 ip (по умолчанию /usr/sbin/ip)
  --once              один снимок (сеть + батарея) и выход
  --dry-run           только stdout, в /dev/kmsg не писать
  --verbose           подробнее в лог
EOF
}

while (my $a = shift @ARGV) {
    if    ($a eq '--bat-interval') { $opt{bat_interval} = 0 + shift @ARGV; }
    elsif ($a eq '--poll')         { $opt{poll}         = 0 + shift @ARGV; }
    elsif ($a eq '--sysfs')        { $opt{sysfs}        = shift @ARGV; }
    elsif ($a eq '--kmsg')         { $opt{kmsg}         = shift @ARGV; }
    elsif ($a eq '--ip')           { $opt{ip}           = shift @ARGV; }
    elsif ($a eq '--once')         { $opt{once} = 1; }
    elsif ($a eq '--dry-run')      { $opt{dry} = 1; }
    elsif ($a eq '--verbose')      { $opt{verbose} = 1; }
    elsif ($a eq '--help' || $a eq '-h') { usage(); exit 0; }
    else { die "неизвестный аргумент: $a (есть --help)\n"; }
}

$opt{sysfs} =~ s{/+$}{} if defined $opt{sysfs};
$opt{sysfs} = '/sys/class/power_supply/battery'
    unless defined $opt{sysfs} && $opt{sysfs} ne '';
$opt{poll} = 5 if $opt{poll} <= 0;
$| = 1;

sub logmsg {
    printf("%s a41-screeninfo: %s\n", strftime('%Y-%m-%d %H:%M:%S', localtime), join(' ', @_));
}

# Отправить строку на экран. Уровень <2> — единственный, который проходит
# фильтр console_loglevel=3 (см. шапку). Каждая запись в /dev/kmsg — одна
# строка printk; этот же текст попадёт и в консоль ttyGS0 (полезно при
# отладке по USB-сериалу).
sub screen {
    my ($text) = @_;
    logmsg($text);
    return if $opt{dry};
    open(my $k, '>', $opt{kmsg}) or do {
        logmsg("не открыть $opt{kmsg} на запись: $!");
        return;
    };
    print $k "<2>$text\n";
    close $k or logmsg("не записать в $opt{kmsg}: $!");
}

sub read_file {
    my ($path) = @_;
    open(my $fh, '<', $path) or return undef;
    my $v = <$fh>;
    close $fh;
    return undef unless defined $v;
    $v =~ s/\s+$//;
    return $v;
}

sub read_sys {
    my ($name) = @_;
    return read_file("$opt{sysfs}/$name");
}

# --- батарея ----------------------------------------------------------------

sub battery_line {
    my $cap  = read_sys('capacity');
    my $st   = read_sys('status');
    my $temp = read_sys('temp');

    return undef unless defined $cap && $cap =~ /^\d+$/;
    $st = '?' unless defined $st && $st ne '';
    my $t = (defined $temp && $temp =~ /^-?\d+$/)
          ? sprintf('%.1fC', $temp / 10.0) : '?';
    return (sprintf('a41: bat %d%% %s %s', $cap, $st, $t), $st);
}

# --- сеть -------------------------------------------------------------------

# Интересные интерфейсы: Wi-Fi, USB-гаджет (rndis0), Ethernet и USB-сетевухи.
# Виртуальные MTK-интерфейсы (rmnet*, ccmni*, p2p0, swlan0, ifb*, dummy*,
# ip*_vti*, sit*) не трогаем: они либо всегда down, либо шумят.
my $IFACE_RE = qr/^(?:wlan\d+|rndis\d+|eth\d+|enx[0-9a-f]+|usb\d+)$/i;

sub ip_addrs {
    my %addrs;
    open(my $fh, '-|', $opt{ip}, '-4', '-o', 'addr', 'show')
        or do { logmsg("не запустить $opt{ip}: $!"); return (); };
    while (my $l = <$fh>) {
        next unless $l =~ /^\d+:\s+(\S+)\s+inet\s+(\S+)/;
        my ($if, $cidr) = ($1, $2);
        $cidr =~ s{/.*$}{};
        push @{ $addrs{$if} }, $cidr;
    }
    close $fh;
    return %addrs;
}

sub iface_up {
    my ($o) = @_;
    return $o =~ /^(?:up|unknown|dormant)$/ ? 1 : 0;
}

sub net_snapshot {
    my (%snap, %op);
    opendir(my $dh, '/sys/class/net') or return ();
    my @ifs = sort grep { $_ =~ $IFACE_RE } readdir($dh);
    closedir $dh;
    return () unless @ifs;

    my $any_up = 0;
    for my $if (@ifs) {
        my $o = read_file("/sys/class/net/$if/operstate");
        $o = 'unknown' unless defined $o;
        $op{$if} = $o;
        $any_up = 1 if iface_up($o);
    }

    # ip запускаем только если хоть один интерфейс поднят — меньше вилок
    my %addrs = $any_up ? ip_addrs() : ();

    for my $if (@ifs) {
        my $up = iface_up($op{$if});
        $snap{$if} = { up => $up, ips => $up ? [ @{ $addrs{$if} || [] } ] : [] };
    }
    return %snap;
}

sub net_up_line {
    my ($if, $ips) = @_;
    return @$ips ? "a41: net $if up $ips->[0]" : "a41: net $if up no-ip";
}

my %net;   # iface -> { up => 0|1, ips => [...] }

sub check_net {
    my %snap = net_snapshot();

    # интерфейс пропал (rndis0 исчезает, когда гаджет отвязан от UDC)
    for my $if (sort keys %net) {
        next if exists $snap{$if};
        screen("a41: net $if gone");
        delete $net{$if};
    }

    for my $if (sort keys %snap) {
        my $cur = $snap{$if};
        my $old = $net{$if};

        if (!$old || $old->{up} != $cur->{up}) {
            screen($cur->{up} ? net_up_line($if, $cur->{ips})
                              : "a41: net $if down");
        } elsif ($cur->{up}) {
            my %was = map { $_ => 1 } @{ $old->{ips} };
            for my $ip (@{ $cur->{ips} }) {
                screen("a41: net $if ip $ip") unless $was{$ip};
            }
            if (@{ $old->{ips} } && !@{ $cur->{ips} }) {
                screen("a41: net $if ip none");
            }
        }
        $net{$if} = $cur;
    }
}

# --- главный цикл -----------------------------------------------------------

$SIG{TERM} = sub { logmsg('получен SIGTERM, завершаюсь'); exit 0; };
$SIG{INT}  = sub { logmsg('получен SIGINT, завершаюсь'); exit 0; };

logmsg(sprintf('старт: сеть — опрос %d с, батарея — раз в %d с%s',
               $opt{poll}, $opt{bat_interval}, $opt{dry} ? ', dry-run' : ''));

my $last_st        = undef;  # прошлый режим заряда (Charging/Discharging/…)
my $next_bat       = 0;      # когда в следующий раз печатать батарею
my $no_batt_warned = 0;

while (1) {
    check_net();

    my ($line, $st) = battery_line();
    if (!defined $line) {
        if (!$no_batt_warned) {
            $no_batt_warned = 1;
            logmsg("нет батареи в $opt{sysfs} — строку батареи не печатаю");
        }
    } else {
        my $now     = time;
        my $changed = defined $last_st && $st ne $last_st;
        if ($changed || ($opt{bat_interval} > 0 && $now >= $next_bat)) {
            screen($line);
            $next_bat = $now + $opt{bat_interval};
        }
        $last_st = $st;
    }

    last if $opt{once};
    sleep $opt{poll};
}
