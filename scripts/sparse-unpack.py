#!/usr/bin/env python3
"""Распаковка Android sparse image (magic 0xed26ff3a) в raw-файл.

    sparse-unpack.py <in.sparse> <out.raw>

Чанки "don't care" и нулевые fill пишутся дырками (seek/truncate), поэтому на
диске образ занимает примерно столько же, сколько сжатый sparse.
"""
import struct
import sys

if len(sys.argv) != 3:
    sys.exit(__doc__)

sp, out = sys.argv[1], sys.argv[2]
src = open(sp, 'rb')
magic, major, minor, fhsz, chsz, blk = struct.unpack('<IHHHHI', src.read(16))
if magic != 0xED26FF3A:
    sys.exit('not a sparse image: %#x' % magic)
total_blks, total_chunks, _crc = struct.unpack('<III', src.read(12))
src.seek(fhsz)
print('sparse v%d.%d blk=%d blocks=%d chunks=%d' %
      (major, minor, blk, total_blks, total_chunks))

CRC, RAW, FILL, DONT = 0xCAC4, 0xCAC1, 0xCAC2, 0xCAC3
dst = open(out, 'wb')
pos = 0
for _ in range(total_chunks):
    ctype, _, csz, tsz = struct.unpack('<HHII', src.read(chsz))
    body = tsz - chsz
    if ctype == RAW:
        left = body
        while left:
            buf = src.read(min(left, 8 << 20))
            dst.write(buf)
            left -= len(buf)
        pos += body
    elif ctype == FILL:
        pat = src.read(4)
        left = csz * blk
        chunk = (pat * ((min(left, 1 << 20) // 4) + 1))[:min(left, 1 << 20)]
        while left:
            dst.write(chunk[:left])
            left -= len(chunk)
        pos += body
    elif ctype == DONT:
        dst.seek(csz * blk, 1)
        pos += csz * blk
    elif ctype == CRC:
        src.seek(body, 1)
    else:
        sys.exit('unknown chunk type %#x' % ctype)
dst.truncate(pos)
print('done: %d bytes -> %s' % (pos, out))
