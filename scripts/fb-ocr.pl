#!/usr/bin/perl
# OCR кадра: разбирает клетки 8x16 (scale=2) по шрифту font_vga_8x16 — тому же,
# что использует a41_screenlog, и печатает прочитанный текст.
# Аргументы: [буфер] [первая_строка] [последняя_строка] [stride] [height]
#
# Таблица шрифта вшита в base64 (символы 32..126, по 16 байт). Пересобрать при
# смене шрифта в драйвере:
#   python3 - <<'EOF'
#   import re, base64
#   v = [int(m.group(1), 16) for m in
#        (re.match(r'\s*0x([0-9a-f]{2}),', l) for l in open(
#            'kernel-src/lib/fonts/font_8x16.c', errors='replace')) if m]
#   print(base64.b64encode(bytes(v[32*16:127*16])).decode())
#   EOF
use strict;
use warnings;
use MIME::Base64 qw(decode_base64);

# 1520 байт = символы 32..126 по 16 байт, вырезаны из kernel-src/lib/fonts/font_8x16.c
my $FONT = decode_base64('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');
my %glyph;
for my $i (0 .. 94) {
    my $key = join('', map { sprintf('%08b', ord(substr($FONT, $i * 16 + $_, 1))) } 0 .. 15);
    $glyph{$key} //= chr(32 + $i);
}

my $b  = $ARGV[0] // 0;
my $r0 = $ARGV[1] // 0;
my $r1 = $ARGV[2] // 31;
my $S  = $ARGV[3] // 4352;
my $H  = $ARGV[4] // 2400;
my $scale = 2;
my $cols  = 67;

open(my $fh, '<:raw', '/dev/fb0') or die "open /dev/fb0: $!";
seek($fh, $b * $S * $H, 0) or die "seek: $!";
my $buf;
sysread($fh, $buf, $S * $H) or die "read: $!";

for my $r ($r0 .. $r1) {
    my $line = '';
    for my $c (0 .. $cols - 1) {
        my $x0 = $c * 8 * $scale;
        my $y0 = $r * 16 * $scale;
        my ($key, $n) = ('', 0);
        for my $gy (0 .. 15) {
            for my $gx (0 .. 7) {
                my $o = ($y0 + $gy * $scale + 1) * $S + ($x0 + $gx * $scale + 1) * 4;
                my ($pb, $pg, $pr) = unpack('C3', substr($buf, $o, 3));
                my $on = ($pr > 60 || $pg > 60 || $pb > 60) ? 1 : 0;
                $n += $on;
                $key .= $on;
            }
        }
        $line .= $n ? ($glyph{$key} // '?') : ' ';
    }
    printf("%2d |%s|\n", $r, $line);
}
