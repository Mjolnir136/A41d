#!/usr/bin/perl
# Статистика кадрового буфера: для каждого буфера — число ненулевых пикселей,
# их bounding box и топ-5 цветов (0xRRGGBB).
use strict;
use warnings;
my $W = $ARGV[0] // 1088;
my $H = $ARGV[1] // 2400;
my $S = $ARGV[2] // 4352;
my $N = $ARGV[3] // 3;
open(my $fh, '<:raw', '/dev/fb0') or die "open /dev/fb0: $!";
my $buf;
for my $b (0 .. $N - 1) {
    my $got = sysread($fh, $buf, $S * $H);
    last unless $got;
    my %col;
    my ($nz, $minx, $maxx, $miny, $maxy) = (0, 1e9, -1, 1e9, -1);
    for (my $y = 0; $y < $H; $y++) {
        my $base = $y * $S;
        for (my $x = 0; $x < $W; $x++) {
            my $o = $base + $x * 4;
            last if $o + 3 > length($buf);
            my ($b1, $g1, $r1) = unpack('C3', substr($buf, $o, 3));
            next if $r1 == 0 && $g1 == 0 && $b1 == 0;
            $nz++;
            $minx = $x if $x < $minx;
            $maxx = $x if $x > $maxx;
            $miny = $y if $y < $miny;
            $maxy = $y if $y > $maxy;
            $col{($r1 << 16) | ($g1 << 8) | $b1}++;
        }
    }
    printf("buf %d: nz=%d", $b, $nz);
    if ($nz) {
        printf(" box x=%d..%d y=%d..%d", $minx, $maxx, $miny, $maxy);
    }
    print "\n";
    my $k = 0;
    for my $c (sort { $col{$b} <=> $col{$a} } keys %col) {
        printf("   color 0x%06x: %d\n", $c, $col{$c});
        last if ++$k >= 5;
    }
}
print "=== end ===\n";
