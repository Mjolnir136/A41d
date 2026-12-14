#!/usr/bin/perl
# evtest-lite.pl — минимальный регистратор evdev-событий (без зависимостей).
#
#   perl evtest-lite.pl [секунды] [eventN ...]
#
# Печатает время, устройство, type/code/value каждой пачки событий.
# По умолчанию слушает все /dev/input/event* и работает 30 секунд.
use strict;
use warnings;
use IO::Select;
use POSIX qw(strftime);

$| = 1;                             # без автопромывки лог в файле «залипает»

my $secs = 30;
if (@ARGV && $ARGV[0] =~ /^\d+$/) { $secs = shift @ARGV; }
my @want = @ARGV ? map { "/dev/input/$_" } @ARGV : sort glob('/dev/input/event*');

my $REC = 24;                       # struct input_event на arm64
my %name;
my $sel = IO::Select->new();
for my $p (@want) {
    open(my $fh, '<:raw', $p) or next;
    $sel->add($fh);
    (my $ev = $p) =~ s{.*/}{};
    my $n = '';
    if (open(my $f, '<', "/sys/class/input/$ev/device/name")) { $n = <$f>; chomp $n; close $f; }
    $name{fileno($fh)} = "$ev:$n";
    printf("%s слушаю %s (%s)\n", strftime('%H:%M:%S', localtime), $p, $n);
}
die "нет доступных event-устройств\n" unless $sel->count();

my %kind = (0 => 'SYN', 1 => 'KEY', 2 => 'REL', 3 => 'ABS', 4 => 'MSC');
my $deadline = time + $secs;
while (time < $deadline) {
    for my $fh ($sel->can_read(0.5)) {
        my $buf = '';
        my $got = sysread($fh, $buf, $REC * 64);
        next unless $got;
        for (my $o = 0; $o + $REC <= $got; $o += $REC) {
            my ($s, $us, $type, $code, $value) = unpack('q q S S l', substr($buf, $o, $REC));
            next if $type == 0 && $code == 0;      # SYN_REPORT — шум
            printf("%s %s %s type=%d code=%d value=%d\n",
                   strftime('%H:%M:%S', localtime), $name{fileno($fh)},
                   $kind{$type} // "t$type", $type, $code, $value);
        }
    }
}
print "=== конец записи ===\n";
