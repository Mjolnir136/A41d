#!/usr/bin/env python3
"""Разбор Android dynamic partitions (LP metadata) в super.img.

    lp-unpack.py info <super.raw>
    lp-unpack.py dump <super.raw> <partition> <out.img>

Геометрия ищется в первых 8 КБ после 0x1000: в стоковом Samsung-образе она
сдвинута на 0x34 (лежит в 0x1034), поэтому смещения метаданных считаются
относительно найденной геометрии, а не от фиксированного 0x2000.
"""
import struct
import sys

GEOM_MAGIC = 0x616C4467
HDR_MAGIC = 0x414C5030
HDR_STRUCT_SIZE = 128


def load_header(buf, off):
    if struct.unpack_from('<I', buf, off)[0] != HDR_MAGIC:
        return None
    header_size, = struct.unpack_from('<I', buf, off + 8)
    tables_size, = struct.unpack_from('<I', buf, off + 44)
    desc = [struct.unpack_from('<III', buf, off + 80 + 12 * k) for k in range(4)]
    return dict(off=off, header_size=header_size, tables_size=tables_size, desc=desc)


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    mode, path = sys.argv[1], sys.argv[2]
    data = open(path, 'rb').read()

    g = data.find(struct.pack('<I', GEOM_MAGIC), 0x1000, 0x1000 + 0x2000)
    if g < 0:
        sys.exit('geometry magic not found')
    gsize, = struct.unpack_from('<I', data, g + 4)
    max_size, slots, _lb = struct.unpack_from('<III', data, g + 40)
    print('geometry @ 0x%x size=%d metadata_max_size=%d slots=%d' % (g, gsize, max_size, slots))

    h = None
    for slot in range(slots):
        for k in range(2):
            off = g + 0x2000 + slot * 2 * max_size + k * max_size
            h = load_header(data, off)
            if h:
                break
        if h:
            break
    if not h:
        sys.exit('metadata header not found')
    print('header @ 0x%x tables_size=%d' % (h['off'], h['tables_size']))

    toff, tnum, tesz = h['desc'][0]
    eoff, _enum, eesz = h['desc'][1]
    boff, bnum, besz = h['desc'][3]
    base = h['off'] + h['header_size']

    parts = []
    for k in range(tnum):
        o = base + toff + k * tesz
        name = data[o:o + 36].split(b'\0')[0].decode()
        _attr, first, num, _grp = struct.unpack_from('<IIII', data, o + 36)
        parts.append((name, first, num))

    if mode == 'info':
        for k in range(bnum):
            o = base + boff + k * besz
            first, _a, _ao, size = struct.unpack_from('<QIIQ', data, o)
            pname = data[o + 28:o + 64].split(b'\0')[0].decode()
            print('blockdev first_sector=%d size=%.1f MiB %s' % (first, size / 2**20, pname))
        for name, first, num in parts:
            print('%-16s extents=%d' % (name, num))
            for k in range(num):
                o = base + eoff + (first + k) * eesz
                ns, ttype, tdata, tsrc = struct.unpack_from('<QIQI', data, o)
                print('    sectors=%d type=%d target=%d src=%d' % (ns, ttype, tdata, tsrc))
        return

    name, out = sys.argv[3], sys.argv[4]
    for pname, first, num in parts:
        if pname != name:
            continue
        with open(out, 'wb') as f:
            for k in range(num):
                o = base + eoff + (first + k) * eesz
                ns, ttype, tdata, _tsrc = struct.unpack_from('<QIQI', data, o)
                if ttype != 0:
                    sys.exit('extent type %d not supported' % ttype)
                start = tdata * 512
                left = ns * 512
                while left:
                    chunk = data[start:start + min(left, 8 << 20)]
                    f.write(chunk)
                    start += len(chunk)
                    left -= len(chunk)
        print('dumped %s -> %s' % (name, out))
        return
    sys.exit('partition %s not found' % name)


main()
