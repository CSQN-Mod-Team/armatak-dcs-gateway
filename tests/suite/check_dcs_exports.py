"""Static check of a DCS install against the gateway DLL: every DCS function the
DLL looks up by name (the "?...@@..." strings in src\\*.cpp) must still be
exported by the DCS DLL it comes from. Runs without starting DCS.

  python tests\\suite\\check_dcs_exports.py "D:\\DCS World" [--json out.json]

Exit code 0 when every symbol is found, 1 otherwise. It also prints the first
bytes of each function, which is what a hook patches: compare them between DCS
versions when a hook stops working.
"""
import glob
import json
import os
import re
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, '..', '..', 'src')
# DLLs the gateway reads exports from, and the modules it recognises by name
EXPORT_DLLS = ['CockpitBase.dll', 'Cockpit_A10C.dll', 'Cockpit_A10C_2.dll', 'wRadio.dll']
MODULE_DLLS = ['FA18C.dll', 'F16C.dll', 'AH64D.dll']


def symbols():
    out = {}
    for path in sorted(glob.glob(os.path.join(SRC, '*.cpp'))):
        for n, line in enumerate(open(path, encoding='utf-8', errors='replace'), 1):
            if line.lstrip().startswith('//'):
                continue
            for s in re.findall(r'"(\?[^"\s]+)"', line):
                out.setdefault(s, '%s:%d' % (os.path.basename(path), n))
    return out


def find_dlls(root, names):
    want = {n.lower(): n for n in names}
    found = {}
    dirs = [os.path.join(root, 'bin-mt'), os.path.join(root, 'bin')]
    dirs += glob.glob(os.path.join(root, 'Mods', 'aircraft', '*', 'bin'))
    for d in dirs:
        if not os.path.isdir(d):
            continue
        for f in os.listdir(d):
            if f.lower() in want and want[f.lower()] not in found:
                found[want[f.lower()]] = os.path.join(d, f)
    return found


def exports(path):
    """name -> first 16 bytes of the function, from the PE export table."""
    d = open(path, 'rb').read()
    pe = struct.unpack_from('<I', d, 0x3C)[0]
    nsec, optsz = struct.unpack_from('<H', d, pe + 6)[0], struct.unpack_from('<H', d, pe + 20)[0]
    opt = pe + 24
    assert struct.unpack_from('<H', d, opt)[0] == 0x20B, 'not a 64-bit DLL'
    exp_rva = struct.unpack_from('<I', d, opt + 112)[0]
    secs = []
    for i in range(nsec):
        o = opt + optsz + 40 * i
        vsize, va, rsize, raw = struct.unpack_from('<IIII', d, o + 8)
        secs.append((va, max(vsize, rsize), raw))

    def off(rva):
        for va, size, raw in secs:
            if va <= rva < va + size:
                return rva - va + raw
        return None
    if not exp_rva:
        return {}
    e = off(exp_rva)
    nnames = struct.unpack_from('<I', d, e + 24)[0]
    funcs, names, ords = (off(x) for x in struct.unpack_from('<III', d, e + 28))
    out = {}
    for i in range(nnames):
        no = off(struct.unpack_from('<I', d, names + 4 * i)[0])
        name = d[no:d.index(b'\0', no)].decode('latin-1')
        frva = struct.unpack_from('<I', d, funcs + 4 * struct.unpack_from('<H', d, ords + 2 * i)[0])[0]
        fo = off(frva)
        out[name] = d[fo:fo + 16].hex(' ') if fo is not None else ''
    return out


def main(argv):
    if len(argv) < 2:
        print(__doc__); return 2
    root = argv[1]
    jpath = argv[argv.index('--json') + 1] if '--json' in argv else None
    syms = symbols()
    dlls = find_dlls(root, EXPORT_DLLS + MODULE_DLLS)
    table = {}
    for n in EXPORT_DLLS:
        if n in dlls:
            table[n] = exports(dlls[n])
    res = {'root': root, 'dlls': dlls, 'missing_dlls': [n for n in EXPORT_DLLS + MODULE_DLLS if n not in dlls], 'symbols': []}
    bad = 0
    for s, where in sorted(syms.items()):
        hit = [(n, t[s]) for n, t in table.items() if s in t]
        if not hit:
            bad += 1
        res['symbols'].append({'symbol': s, 'source': where, 'found_in': [h[0] for h in hit], 'first_bytes': hit[0][1] if hit else None})
        print('%-4s %-22s %s  [%s]%s' % ('ok' if hit else 'MISS', ','.join(h[0] for h in hit) or '-', s[:90], where,
                                        ('  ' + hit[0][1]) if hit else ''))
    for n in res['missing_dlls']:
        # the A-10C II cockpit DLL name differs between installs: only one of the two is needed
        if n in ('Cockpit_A10C.dll', 'Cockpit_A10C_2.dll') and ('Cockpit_A10C.dll' in dlls or 'Cockpit_A10C_2.dll' in dlls):
            continue
        print('MISS DLL', n); bad += 1
    res['ok'] = bad == 0
    print('RESULT %s: %d symbols, %d problem(s)' % ('PASS' if bad == 0 else 'FAIL', len(syms), bad))
    if jpath:
        json.dump(res, open(jpath, 'w'), indent=1)
    return 0 if bad == 0 else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv))
