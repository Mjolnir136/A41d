#!/usr/bin/perl
# Монитор /dev/input/eventN: печатает нажатия/отпускания клавиш с именами кодов.
# Нужен, чтобы узнать, каким кодом ядро отдаёт кнопку Power на A41.
#
#   perl input-watch.pl            # все /dev/input/event* , 15 секунд
#   perl input-watch.pl 30         # 30 секунд
#   perl input-watch.pl 30 2       # только event2
#
# Формат struct input_event (arm64, 64-bit): 16 байт timeval + u16 type + u16 code + s32 value
use strict;
use warnings;
use IO::Select;

my $secs   = shift @ARGV // 15;
my $only   = shift @ARGV;
my $RECORD = 24;

my %keyname = (
    114 => 'KEY_VOLUMEDOWN', 115 => 'KEY_VOLUMEUP', 116 => 'KEY_POWER',
    139 => 'KEY_MENU', 158 => 'KEY_BACK', 172 => 'KEY_HOMEPAGE',
    143 => 'KEY_WAKEUP', 152 => 'KEY_POWER2', 0 => 'KEY_RESERVED',
    370 => '?370', 371 => '?371', 372 => '?372', 24 => '?24',
);
my %typename = (0 => 'SYN', 1 => 'KEY', 2 => 'REL', 3 => 'ABS', 4 => 'MSC',
                17 => 'LED', 21 => 'FF');

sub devname {
    my $ev = shift;                                   # eventN
    my $p = "/sys/class/input/$ev/device/name";
    open(my $f, '<', $p) or return '?';
    my $s = <$f>;
    close $f;
    chomp $s;
    return $s;
}

my @paths = $only ? ("/dev/input/event$only")
                  : grep { -r $_ } glob('/dev/input/event*');
die "нет /dev/input/event*\n" unless @paths;

printf("слушаю %d сек: %s\n", $secs,
       join(', ', map { my $n = $_; $n =~ s{.*/}{}; "$_ (" . devname($n) . ')' } @paths));

my $sel = IO::Select->new();
my %fh_name;
for my $p (@paths) {
    open(my $fh, '<:raw', $p) or do { warn "open $p: $!\n"; next };
    $sel->add($fh);
    $fh_name{fileno($fh)} = $p;
}

my $end = time + $secs;
while (time < $end) {
    my @r = $sel->can_read(0.25);
    for my $fh (@r) {
        my $buf = '';
        my $got = sysread($fh, $buf, $RECORD * 64);
        next unless $got;
        for (my $o = 0; $o + $RECORD <= $got; $o += $RECORD) {
            my ($sec, $usec, $type, $code, $value) =
                unpack('q q S S l', substr($buf, $o, $RECORD));
            next if $type == 0 && $code == 0;          # голый SYN_REPORT
            my $t = $typename{$type} // "T$type";
            if ($type == 1) {
                my $kn = $keyname{$code} // "code$code";
                printf("%s: KEY %-16s code=%3d value=%d\n", $fh_name{fileno($fh)}, $kn, $code, $value);
            } else {
                printf("%s: %s code=%d value=%d\n", $fh_name{fileno($fh)}, $t, $code, $value);
            }
        }
    }
}
print "конец\n";
