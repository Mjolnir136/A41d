#!/usr/bin/perl
# a41-powerkey.pl — кнопка Power на Samsung A41 для Debian без logind.
#
# Слушает evdev-устройства клавиатуры ("mtk-kpd"): PMIC MT6358 отдаёт нажатие
# Power по IRQ pwrkey → pmic_irq.c:key_int_handler() → kpd_pwrkey_pmic_handler()
# → evdev-код 116 (подробности в docs/07-power.md).
#
# Логика — по УДЕРЖАНИЮ и короткому нажатию:
#   * короткое нажатие (< --hold секунд) — включить/выключить экран
#     (/usr/local/sbin/a41-screen.sh toggle: fb0/blank 0/4, docs/07-power.md);
#   * удержание >= --hold секунд — мягкое выключение: systemctl poweroff.
# Клавиша опрашивается по событиям value=1 (нажатие) / value=0 (отпускание),
# value=2 (автоповтор) игнорируется. Если событие отпускания потерялось,
# таймер всё равно сработает.
#
# Код клавиши настраивается (--code), т.к. на MTK/PMIC он берётся из DT
# (mediatek,kpd-sw-pwrkey) и может быть не 116.
#
#   perl a41-powerkey.pl                 # боевой режим, удержание 2 с
#   perl a41-powerkey.pl --hold 3        # удержание 3 с
#   perl a41-powerkey.pl --dry-run       # только печатать события/решения
#   perl a41-powerkey.pl --dev 2 --code 116
#
# В systemd (a41-powerkey.service) работает как Type=simple.
use strict;
use warnings;
use IO::Select;
use Time::HiRes qw(time);
use POSIX qw(strftime);

$| = 1;                        # не буферизовать вывод: строки сразу уходят в journal

my $EV_KEY   = 1;
my $RECORD   = 24;             # struct input_event на arm64
my @codes    = (116);          # KEY_POWER
my $want_dev = undef;          # "event2" или имя устройства
my $dry      = 0;
my $verbose  = 0;
my $action   = '';
my $hold     = 2.0;            # порог удержания, секунды
my $screen_cmd = '/usr/local/sbin/a41-screen.sh';   # короткое нажатие: toggle экрана

while (my $a = shift @ARGV) {
    if    ($a eq '--code')    { push @codes, shift @ARGV; }
    elsif ($a eq '--dev')     { $want_dev = shift @ARGV; }
    elsif ($a eq '--action')  { $action = shift @ARGV; }
    elsif ($a eq '--screen-cmd') { $screen_cmd = shift @ARGV; }
    elsif ($a eq '--hold')    { $hold = shift @ARGV; }
    elsif ($a eq '--dry-run') { $dry = 1; $verbose = 1; }
    elsif ($a eq '--verbose') { $verbose = 1; }
    else { die "неизвестный аргумент: $a\n"; }
}
die "некорректный --hold: $hold (нужно число > 0)\n"
    unless $hold =~ /^\d+(?:\.\d+)?$/ && $hold > 0;
my %want_code = map { $_ => 1 } @codes;

sub logmsg { printf("%s a41-powerkey: %s\n", strftime('%Y-%m-%d %H:%M:%S', localtime), join(' ', @_)); }

sub read_name {
    my $ev = shift;                                  # eventN
    open(my $f, '<', "/sys/class/input/$ev/device/name") or return '';
    my $s = <$f>;
    close $f;
    chomp $s;
    return $s;
}

sub pick_devices {
    return ("/dev/input/$want_dev") if $want_dev && $want_dev =~ /^event\d+$/;
    my @out;
    for my $p (sort glob('/dev/input/event*')) {
        (my $ev = $p) =~ s{.*/}{};
        my $n = read_name($ev);
        if ($want_dev) {
            push @out, $p if $n eq $want_dev;
            next;
        }
        push @out, $p if $n =~ /kpd|keypad|pmic|pwrkey/i;
    }
    return @out;
}

sub do_poweroff {
    my $cmd = $action;
    if (!$cmd) {
        $cmd = -x '/usr/bin/systemctl' ? '/usr/bin/systemctl poweroff'
             : -x '/sbin/poweroff'     ? '/sbin/poweroff'
             : 'poweroff';
    }
    logmsg("выполняю: $cmd");
    system($cmd);
    logmsg('команда завершена, код ' . ($? >> 8));
}

sub toggle_screen {
    unless (-x $screen_cmd) {
        logmsg("переключение экрана пропущено: нет $screen_cmd");
        return;
    }
    logmsg("переключаю экран: $screen_cmd toggle");
    system($screen_cmd, 'toggle');
    logmsg('экран переключён, код ' . ($? >> 8));
}

logmsg('старт, коды: ' . join(',', @codes) . ($dry ? ' (dry-run)' : ''));

my @devs = pick_devices();
my @paths = @devs ? @devs : grep { -r $_ } glob('/dev/input/event*');
logmsg('не нашёл устройств клавиатуры, слушаю все /dev/input/event*') unless @devs;
die "нет доступных /dev/input/event*\n" unless @paths;

my $sel = IO::Select->new();
my %name_of;
for my $p (@paths) {
    open(my $fh, '<:raw', $p) or do { logmsg("open $p: $!"); next };
    $sel->add($fh);
    (my $ev = $p) =~ s{.*/}{};
    $name_of{fileno($fh)} = read_name($ev) || $ev;
    logmsg("слушаю $p (" . $name_of{fileno($fh)} . ')');
}

my $press_at;                  # время нажатия целевой клавиши (undef — не нажата)
my $fired = 0;                 # по текущему нажатию решение уже принято

logmsg(sprintf('порог удержания: %.1f с', $hold));

while (1) {
    # Ждём события не дольше, чем осталось до порога удержания.
    my $timeout = 1;
    if (defined $press_at && !$fired) {
        my $left = $hold - (time - $press_at);
        $timeout = $left > 0 ? $left : 0;
    }

    my @r = $sel->can_read($timeout);
    for my $fh (@r) {
        my $buf = '';
        my $got = sysread($fh, $buf, $RECORD * 32);
        next unless $got;
        for (my $o = 0; $o + $RECORD <= $got; $o += $RECORD) {
            my (undef, undef, $type, $code, $value) = unpack('q q S S l', substr($buf, $o, $RECORD));
            next unless $type == $EV_KEY;
            next if $value == 2;                       # автоповтор не интересен
            if (!$want_code{$code}) {
                logmsg(sprintf('%s: посторонняя клавиша code=%d value=%d', $name_of{fileno($fh)}, $code, $value))
                    if $verbose;
                next;
            }

            if ($value == 1) {                         # нажатие
                $press_at = time;
                $fired = 0;
                logmsg(sprintf('%s: KEY_POWER нажата (code=%d), жду %.1f с удержания',
                               $name_of{fileno($fh)}, $code, $hold));
            } elsif ($value == 0) {                    # отпускание
                if (defined $press_at && !$fired) {
                    logmsg(sprintf('%s: отпущена через %.3f с — короче %.1f с, переключаю экран',
                                   $name_of{fileno($fh)}, time - $press_at, $hold));
                    if ($dry) {
                        logmsg('dry-run: экран не переключаю');
                    } else {
                        toggle_screen();
                    }
                } elsif ($verbose) {
                    logmsg(sprintf('%s: KEY_POWER отпущена (code=%d)', $name_of{fileno($fh)}, $code));
                }
                $press_at = undef;
            }
        }
    }

    # Порог пройден, а отпускания так и не было — выключаемся.
    if (defined $press_at && !$fired && time - $press_at >= $hold) {
        $fired = 1;
        my $held = time - $press_at;
        logmsg(sprintf('удержание %.2f с (порог %.1f с) — выключаю', $held, $hold));
        if ($dry) {
            logmsg('dry-run: выключение не выполняю');
        } else {
            do_poweroff();
        }
    }
}
