#!/usr/bin/perl
# ASCII-карта кадрового буфера: 1 символ на клетку 16x32 px (клетка глифа при scale=2).
# Считаются ВСЕ пиксели клетки, поэтому тонкие штрихи шрифта не теряются:
#   '#' — >= 8 ярких пикселей, '+' — 1..7, '.' — пусто.
# Аргументы: W H stride буферов [первая_строка [последняя_строка]] (строки — в клетках).
use strict;
use warnings;
my $W  = $ARGV[0] // 1088;
my $H  = $ARGV[1] // 2400;
my $S  = $ARGV[2] // 4352;
my $N  = $ARGV[3] // 1;
my $Y0 = $ARGV[4] // 0;
my $Y1 = $ARGV[5] // -1;            # -1 — до последней строки экрана
my $cw = 16;
my $ch = 32;
open(my $fh, '<:raw', '/dev/fb0') or die "open /dev/fb0: $!";
my $buf;
for my $b (0 .. $N - 1) {
    my $got = sysread($fh, $buf, $S * $H);
    last unless $got;
    printf("=== buffer %d (%d bytes) ===\n", $b, $got);
    my $cols = int($W / $cw);
    my $rows = int($H / $ch);
    my $last = $Y1 < 0 ? $rows - 1 : $Y1;
    for my $ry ($Y0 .. $last) {
        my $line = sprintf('%3d ', $ry);
        for my $rx (0 .. $cols - 1) {
            my $n = 0;
            for my $y ($ry * $ch .. $ry * $ch + $ch - 1) {
                my $base = $y * $S;
                for my $x ($rx * $cw .. $rx * $cw + $cw - 1) {
                    my $o = $base + $x * 4;
                    next if $o + 3 > length($buf);
                    my ($pb, $pg, $pr) = unpack('C3', substr($buf, $o, 3));
                    $n++ if $pr > 60 || $pg > 60 || $pb > 60;
                }
            }
            $line .= $n >= 8 ? '#' : $n ? '+' : '.';
        }
        print $line, "\n";
    }
}
print "=== end ===\n";
