#!/usr/bin/env python3
"""Разбор ET_REL aarch64-модуля wmt_drv.ko (стоковый или наш).

Что делает:
  * находит статические таблицы `struct init_script`
    { PUINT8 cmd; UINT32 cmdSz; PUINT8 evt; UINT32 evtSz; PINT8 str; }
    (40 байт) по .data + .rela.data и печатает их;
  * печатает `consys_get_options()` (константа OPT_* в регистре);
  * с `--calls <func>` печатает функции, которые вызывают <func>.

Требуется capstone (`pip install capstone`). Пример:

    debugfs -R 'dump /lib/modules/wmt_drv.ko /tmp/wmt_drv.ko' vendor.img
    python3 scripts/dump-wmt-ko.py /tmp/wmt_drv.ko
    python3 scripts/dump-wmt-ko.py /tmp/wmt_drv.ko --calls mtk_wcn_soc_sw_init
"""

import struct
import sys

R_CALL = (282, 283)


def load(path):
    d = open(path, 'rb').read()
    assert d[:4] == b'\x7fELF' and d[4] == 2, 'нужен ELF64 (aarch64 .ko)'
    shoff, = struct.unpack_from('<Q', d, 0x28)
    shentsize, shnum, shstrndx = struct.unpack_from('<HHH', d, 0x3a)
    secs = []
    for i in range(shnum):
        o = shoff + i * shentsize
        (name, typ, flags, addr, off, size, link, info, align,
         entsize) = struct.unpack_from('<IIQQQQIIQQ', d, o)
        secs.append(dict(name_off=name, type=typ, off=off, size=size,
                         link=link, info=info, entsize=entsize, idx=i))
    shstr = secs[shstrndx]

    def sname(s):
        end = d.index(b'\0', shstr['off'] + s['name_off'])
        return d[shstr['off'] + s['name_off']:end].decode('latin1')

    for s in secs:
        s['name'] = sname(s)
    byname = {s['name']: s for s in secs}

    symtab = byname['.symtab']
    strtab = secs[symtab['link']]
    syms = []
    for i in range(symtab['size'] // 24):
        o = symtab['off'] + i * 24
        st_name, st_info, st_other, st_shndx, st_value, st_size = \
            struct.unpack_from('<IBBHQQ', d, o)
        end = d.index(b'\0', strtab['off'] + st_name)
        syms.append(dict(name=d[strtab['off'] + st_name:end].decode('latin1'),
                         shndx=st_shndx, value=st_value, size=st_size,
                         type=st_info & 0xf))
    return d, secs, byname, syms


def sec_bytes(d, s):
    return d[s['off']:s['off'] + s['size']]


def relocs(d, secs, byname, syms, secname):
    """r_offset -> (section, target_offset, sym_name, type)"""
    rela = byname[secname]
    out = {}
    for i in range(rela['size'] // 24):
        o = rela['off'] + i * 24
        r_offset, r_info, r_addend = struct.unpack_from('<QQq', d, o)
        rtype = r_info & 0xffffffff
        sym = syms[r_info >> 32]
        sec = secs[sym['shndx']] if 0 < sym['shndx'] < len(secs) else None
        tgt = sym['value'] + r_addend if sec else None
        out[r_offset] = (sec, tgt, sym['name'], rtype)
    return out


def dump_init_scripts(d, secs, byname, syms):
    data = byname['.data']
    dbytes = sec_bytes(d, data)
    rel = relocs(d, secs, byname, syms, '.rela.data')
    entries = []
    for off, (sec, tgt, nm, rtype) in rel.items():
        if not sec or sec['name'] != '.rodata.str1.1':
            continue
        base = off - 32               # поле str идёт последним (смещение 32)
        if base < 0 or base + 40 > len(dbytes):
            continue
        cmd_r, evt_r = rel.get(base), rel.get(base + 16)
        if not cmd_r or not evt_r:
            continue
        csz = struct.unpack_from('<I', dbytes, base + 8)[0]
        esz = struct.unpack_from('<I', dbytes, base + 24)[0]
        if not (0 < csz <= 96 and 0 < esz <= 96):
            continue
        if not (cmd_r[0] and evt_r[0]):
            continue
        strv = sec_bytes(d, sec)[tgt:].split(b'\0')[0].decode('latin1')
        cmdb = sec_bytes(d, cmd_r[0])[cmd_r[1]:cmd_r[1] + csz]
        evtb = sec_bytes(d, evt_r[0])[evt_r[1]:evt_r[1] + esz]
        entries.append((base, strv, cmdb, evtb))
    entries.sort()
    print('== init_script tables (.data): %d entries' % len(entries))
    prev = None
    for base, strv, cmdb, evtb in entries:
        if prev is None or base != prev + 40:
            print('-- table @0x%04x' % base)
        prev = base
        print('   %-34s cmd %s' % (strv[:34], ' '.join('%02x' % b for b in cmdb)))
        print('   %-34s evt %s' % ('', ' '.join('%02x' % b for b in evtb)))


def show_options(d, secs, byname, syms):
    """consys_get_options(): movz/movk w0 — собираем 32-битную константу."""
    text = byname['.text']
    for s in syms:
        if s['name'] != 'consys_get_options':
            continue
        code = sec_bytes(d, text)[s['value']:s['value'] + 16]
        val = 0
        for w in struct.unpack_from('<4I', code, 0):
            if (w & 0x7f800000) == 0x52800000:      # movz
                val |= ((w >> 5) & 0xffff)
            elif (w & 0x7f800000) == 0x72800000:    # movk
                val |= ((w >> 5) & 0xffff) << (((w >> 21) & 3) * 16)
            elif val:
                break
        print('== consys_get_options = 0x%08x (bits %s)'
              % (val, ','.join(str(b) for b in range(32) if val >> b & 1)))
        return
    print('== consys_get_options: символ не найден (возможно, inlined)')


def show_calls(d, secs, byname, syms, func):
    text = byname['.text']
    rel = relocs(d, secs, byname, syms, '.rela.text')
    funcs = sorted((s['value'], s['size'], s['name']) for s in syms
                   if s['shndx'] == text['idx'] and s['size'] > 0)

    def owner(off):
        for v, sz, n in funcs:
            if v <= off < v + sz:
                return n
        return '?'

    print('== callers of %s:' % func)
    for off, (sec, tgt, nm, rtype) in sorted(rel.items()):
        if rtype in R_CALL and nm == func:
            print('   0x%05x in %s' % (off, owner(off)))


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    path, args = sys.argv[1], sys.argv[2:]
    d, secs, byname, syms = load(path)
    if '--calls' in args:
        show_calls(d, secs, byname, syms, args[args.index('--calls') + 1])
        return
    show_options(d, secs, byname, syms)
    dump_init_scripts(d, secs, byname, syms)


if __name__ == '__main__':
    main()
