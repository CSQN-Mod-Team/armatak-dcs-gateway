"""Tests tools/make_omm_repo.py on a stand-in release zip made from this checkout.

    pip install xxhash
    python tests/test_omm_repo.py
"""
import base64, io, re, sys, tempfile, unittest, zipfile, zlib
import xml.etree.ElementTree as ET
from contextlib import redirect_stdout
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / 'tools'))
import make_omm_repo as omm  # noqa: E402
import xxhash  # noqa: E402


def stand_in(folder):
    path = folder / 'ArmaTAK-DCS-gateway-v9.8.7.zip'
    with zipfile.ZipFile(path, 'w') as z:
        for sub in ('install.ps1', 'lua', 'launcher', 'monitor', 'docs/user-manual.md', 'docs/user-manual.pdf'):
            src = ROOT / sub
            for f in ([src] if src.is_file() else sorted(src.rglob('*'))):
                z.write(f, 'gw/' + f.relative_to(ROOT).as_posix())
        z.writestr('gw/out/armatak_sadl.dll', b'dll')
        z.writestr('gw/out/armatak_vdd.exe', b'exe')
    return path


class Repository(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.zip = stand_in(self.tmp)

    def build(self, *args):
        with redirect_stdout(io.StringIO()):
            omm.main([*args, '--out', str(self.tmp / 'site')])
        return self.tmp / 'site'

    def test_package(self):
        site = self.build(str(self.zip), '--unsigned')
        package = site / 'files' / 'ArmaTAK-DCS-Gateway_v9.8.7.ozp'
        with zipfile.ZipFile(package) as z:
            names = z.namelist()
            define = ET.fromstring(z.read('ModPack.xml'))
        top = define.findtext('install') + '/'
        inside = [n[len(top):] for n in names if n.startswith(top) and n != top]
        files = [n for n in inside if not n.endswith('/')]

        # nothing of the pilot's own, and no second updater
        self.assertEqual([n for n in inside if n.startswith('Config')], [])
        self.assertFalse(any(n.endswith('Install-Release.ps1') for n in files))
        # every folder is listed before what is in it
        for i, n in enumerate(inside):
            parent = n.rstrip('/').rpartition('/')[0]
            if parent:
                self.assertIn(parent + '/', inside[:i], n)
        # every gateway module that install.ps1 copies for a pilot is there
        for lua in (ROOT / 'lua').glob('armatak_*.lua'):
            if lua.name == 'armatak_video_hook.lua':   # DCS Video Downlink's
                continue
            where = 'Scripts/Hooks/' if lua.name.endswith('_hook.lua') else 'Mods/tech/ArmaTAK-SADL/lua/'
            self.assertIn(where + lua.name, files)

    def test_licence_travels_with_the_package(self):
        with zipfile.ZipFile(self.zip, 'a') as z:
            z.writestr('gw/LICENSE', b'GPL')
            z.writestr('gw/THIRD-PARTY.md', b'MIT')
        site = self.build(str(self.zip), '--unsigned')
        with zipfile.ZipFile(site / 'files' / 'ArmaTAK-DCS-Gateway_v9.8.7.ozp') as z:
            mod = 'ArmaTAK-DCS-Gateway_v9.8.7/Mods/tech/ArmaTAK-SADL/'
            self.assertEqual(z.read(mod + 'LICENSE'), b'GPL')
            self.assertEqual(z.read(mod + 'THIRD-PARTY.md'), b'MIT')

    def test_help_scripts_and_marker(self):
        mod = 'ArmaTAK-DCS-Gateway_v9.8.7/Mods/tech/ArmaTAK-SADL/'
        three = [mod + n for n in ('Gateway-Tools.ps1', 'Gateway-Lib.ps1', 'installed-by-omm.txt')]
        package = Path('files') / 'ArmaTAK-DCS-Gateway_v9.8.7.ozp'
        with zipfile.ZipFile(self.build(str(self.zip), '--unsigned') / package) as z:
            self.assertEqual([n for n in three if n not in z.namelist()], [])
        # a release from before the HELP tab gets none of them
        old = self.tmp / 'old' / self.zip.name
        old.parent.mkdir()
        with zipfile.ZipFile(self.zip) as src, zipfile.ZipFile(old, 'w') as dst:
            for n in src.namelist():
                if not n.startswith('gw/launcher/Gateway-'):
                    dst.writestr(n, src.read(n))
        with zipfile.ZipFile(self.build(str(old), '--unsigned') / package) as z:
            self.assertEqual([n for n in three if n in z.namelist()], [])

    def test_shortcut_advice_follows_the_launcher(self):
        newer = self.tmp / 'new' / self.zip.name
        newer.parent.mkdir()
        with zipfile.ZipFile(self.zip) as src, zipfile.ZipFile(newer, 'w') as dst:
            for n in src.namelist():
                data = src.read(n)
                if n == 'gw/launcher/Start-DCS-TGP.ps1':
                    data += b'function Add-FirstRunShortcut {} function Install-MissingParts {}'
                dst.writestr(n, data)
        site = self.build(str(newer), '--unsigned')
        with zipfile.ZipFile(site / 'files' / 'ArmaTAK-DCS-Gateway_v9.8.7.ozp') as z:
            text = z.read('ModPack.xml').decode()
        self.assertIn('the first start puts a shortcut', text)
        self.assertNotIn('make a shortcut', text)
        self.assertIn('offers\nto install what is missing', text)

    def test_reference(self):
        site = self.build(str(self.zip), '--unsigned')
        repo = ET.parse(site / 'default.xml').getroot()
        self.assertEqual(repo.tag, 'Open_Mod_Manager_Repository')
        mod = repo.find('references/mod')
        data = (site / repo.findtext('downpath') / mod.get('file')).read_bytes()
        self.assertEqual(mod.get('ident'), 'ArmaTAK-DCS-Gateway_v9.8.7')
        self.assertEqual(int(mod.get('bytes')), len(data))
        self.assertEqual(mod.get('xxhsum'), xxhash.xxh3_64(data).hexdigest())
        d = mod.find('description')
        text = zlib.decompress(base64.b64decode(d.text.split(',', 1)[1]))
        self.assertEqual(len(text), int(d.get('bytes')))
        # the same release gives the same package
        self.build(str(self.zip), '--unsigned')
        self.assertEqual((site / 'files' / mod.get('file')).read_bytes(), data)

    def test_unsigned_release_is_refused(self):
        with self.assertRaisesRegex(SystemExit, 'signature file is missing'):
            self.build(str(self.zip))
        Path(str(self.zip) + '.sig.json').write_text(
            '{"product":"armatak-dcs-gateway","version":"9.8.7","size":1,"sha256":"0","signature":""}')
        with self.assertRaisesRegex(SystemExit, 'not the file that was signed'):
            self.build(str(self.zip))
        self.assertFalse((self.tmp / 'site').exists())

    def test_keys_and_empty(self):
        self.assertEqual(len(omm.release_keys()), 2)
        repo = ET.parse(self.build('--empty') / 'default.xml').getroot()
        self.assertEqual(repo.find('references').get('count'), '0')

    def test_release_files(self):
        out = self.build(str(self.zip), '--unsigned', '--package')
        self.assertEqual(sorted(p.name for p in out.iterdir()),
                         ['ArmaTAK-DCS-Gateway_v9.8.7.ozp', 'DCS-Data-Gateway-Pilot-Setup.cmd'])
        self.assertEqual((out / 'DCS-Data-Gateway-Pilot-Setup.cmd').read_bytes(), omm.SETUP.read_bytes())

    def test_video_release_files(self):
        path = self.tmp / 'DCS-Video-Downlink-v9.8.7.zip'
        lua = ('sadl_format', 'dl_ui', 'tgp_video', 'video_hook')
        with zipfile.ZipFile(path, 'w') as z:
            for name in ['install.ps1', 'LICENSE', 'README.md', 'VIDEO-ONLY.txt', 'launcher/Start-DCS-TGP.cmd',
                         'launcher/Start-DCS-TGP.ps1', 'monitor/ArmaTAK-TGP.lua', 'lua/ArmaTAK-SADL.example.lua',
                         'out/armatak_sadl.dll', 'out/armatak_vdd.exe'] + [f'lua/armatak_{n}.lua' for n in lua]:
                z.writestr('v/' + name, name)
        out = self.build(str(path), '--unsigned', '--package')
        with zipfile.ZipFile(out / 'DCS-Video-Downlink_v9.8.7.ozp') as z:
            top = 'DCS-Video-Downlink_v9.8.7/'
            self.assertEqual(z.read(top + 'Scripts/Hooks/armatak_sadl_hook.lua'), b'lua/armatak_video_hook.lua')
            self.assertIn(top + 'Mods/tech/ArmaTAK-SADL/lua/armatak_tgp_video.lua', z.namelist())
            self.assertFalse(any('composer' in n or 'armatak_video_hook' in n for n in z.namelist()))
        setup = (out / 'DCS-Video-Downlink-Setup.cmd').read_bytes()
        self.assertIn(b"$edition = 'video'", setup)
        self.assertNotIn(b"$edition = 'gateway'", setup)


if __name__ == '__main__':
    unittest.main()
