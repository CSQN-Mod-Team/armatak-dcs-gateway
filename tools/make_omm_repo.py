#!/usr/bin/env python3
"""Builds an Open Mod Manager (OMM) repository from gateway release zips.

    python tools/make_omm_repo.py ArmaTAK-DCS-gateway-v0.8.1.zip --out omm-site
    python tools/make_omm_repo.py --empty --out omm-site      # no release yet
    python tools/make_omm_repo.py <release zip> --package --out <folder>
        # the two files to attach to a release: the OMM package and the setup file

Release zips of the gateway and of DCS Video Downlink are both read.

The output folder is a static web site: default.xml (the repository OMM reads),
files/*.ozp (the packages) and index.html (instructions for pilots).

A release zip is only published if the signature beside it (<zip>.sig.json)
was made with a release key in Install-Release.ps1. OMM itself checks only a
checksum, so this is where an unsigned or changed zip is stopped.
--unsigned skips the check, for local tests.

Needs: pip install xxhash
"""
import argparse
import base64
import hashlib
import html
import json
import re
import shutil
import sys
import uuid
import zipfile
import zlib
from pathlib import Path
from xml.sax.saxutils import escape, quoteattr

ROOT = Path(__file__).resolve().parent.parent
PRODUCT = 'armatak-dcs-gateway'
NAME = 'ArmaTAK-DCS-Gateway'
CATEGORY = 'CSQN'
TITLE = 'DCS Data Gateway'
MOD = 'Mods/tech/ArmaTAK-SADL'
HOOKS = ('armatak_sadl_hook.lua', 'armatak_dl_composer_hook.lua', 'armatak_hub_server_hook.lua')
# DCS Video Downlink, the video-only edition (tools/Make-VideoZip.ps1), is signed under its own name.
VIDEO_PRODUCT = 'dcs-video-downlink'
VIDEO_NAME = 'DCS-Video-Downlink'
SETUP = ROOT / 'setup' / 'DCS-Data-Gateway-Pilot-Setup.cmd'

DESCRIPTION = """DCS Data Gateway {version}

Set OMM's target folder to your DCS folder in Saved Games
(for example C:\\Users\\you\\Saved Games\\DCS). Close DCS before you install,
update or remove it. An update is not installed until you press Install in
Local Library.

If you installed the gateway with install.ps1 before, remove that first:
  powershell -ExecutionPolicy Bypass -File install.ps1 -Uninstall
Your settings are kept.

Settings: Config\\ArmaTAK-SADL.lua. You only need it to change a default;
copy Mods\\tech\\ArmaTAK-SADL\\ArmaTAK-SADL.example.lua there to start.
OMM never changes or removes it.

Pod video: needs ffmpeg and the Parsec Virtual Display Adapter. Start DCS with
Mods\\tech\\ArmaTAK-SADL\\Start-DCS-TGP.cmd (make a shortcut to it if you like).

Manual: Mods\\tech\\ArmaTAK-SADL\\docs\\user-manual.pdf, or the MANUAL tab in
the cockpit (Ctrl+Shift+D).
"""


VIDEO_DESCRIPTION = """DCS Video Downlink {version}: your targeting pod picture on ATAK.

Set OMM's target folder to your DCS folder in Saved Games
(for example C:\\Users\\you\\Saved Games\\DCS). Close DCS before you install,
update or remove it. An update is not installed until you press Install in
Local Library.

It takes the place of the full DCS Data Gateway. Remove that first: in OMM
press Uninstall, or for an install.ps1 copy run install.ps1 -Uninstall.

Start DCS as usual, then press Ctrl+Shift+D in the cockpit and START STREAM.
It needs ffmpeg: winget install Gyan.FFmpeg

In the OH-58D, or if the window says the screen is captured, start DCS with
Mods\\tech\\ArmaTAK-SADL\\Start-DCS-TGP.cmd instead (the first start puts a
shortcut on the desktop). It hides the screen capture on a virtual display, and
offers to install the driver and ffmpeg.
"""


def release_keys():
    text = (ROOT / 'Install-Release.ps1').read_text(encoding='utf-8-sig')
    block = text[text.index('$PublicKeys = @('):]
    block = block[:block.index('\n)')]
    return re.findall(r"^\s*'([A-Za-z0-9+/=]{500,})'", block, re.M)


def signed_by(text, signature, key):
    """RSA-3072, SHA-256, PKCS#1 v1.5, exponent 65537 (see Install-Release.ps1)."""
    n = int.from_bytes(base64.b64decode(key), 'big')
    sig = base64.b64decode(signature)
    if len(sig) != 384:
        return False
    digest_info = bytes.fromhex('3031300d060960864801650304020105000420') + hashlib.sha256(text).digest()
    expected = b'\x00\x01' + b'\xff' * (384 - len(digest_info) - 3) + b'\x00' + digest_info
    return pow(int.from_bytes(sig, 'big'), 65537, n).to_bytes(384, 'big') == expected


def release_top(release):
    top = next(n for n in release.namelist() if n.endswith('/install.ps1') or n == 'install.ps1')
    return top[:-len('install.ps1')]


def is_video(zip_path):
    with zipfile.ZipFile(zip_path) as release:
        return release_top(release) + 'VIDEO-ONLY.txt' in release.namelist()


def check_signature(zip_path, keys):
    sig_path = Path(str(zip_path) + '.sig.json')
    if not sig_path.is_file():
        raise SystemExit(f'NOT PUBLISHED: the signature file is missing: {sig_path}')
    s = json.loads(sig_path.read_text(encoding='utf-8-sig'))
    data = zip_path.read_bytes()
    sha = hashlib.sha256(data).hexdigest()
    version = str(s.get('version', ''))
    product = VIDEO_PRODUCT if is_video(zip_path) else PRODUCT
    if s.get('product') != product or str(s.get('size')) != str(len(data)) or s.get('sha256') != sha:
        raise SystemExit(f'NOT PUBLISHED: {zip_path.name} is not the file that was signed')
    text = f'product={product}\nversion={version}\nsize={len(data)}\nsha256={sha}\n'.encode()
    if not any(signed_by(text, s.get('signature', ''), k) for k in keys):
        raise SystemExit(f'NOT PUBLISHED: {zip_path.name}: the signature was not made with a release key')
    return version
OMM_MARKER = b'Installed by Open Mod Manager. Update or remove the gateway there.\n'


def installed_files(release, top):
    """{path under Saved Games\\DCS: bytes}, the files install.ps1 copies for a pilot.

    Nothing under Config/: OMM would overwrite a pilot's settings on install and
    put the old ones back on removal. Install-Release.ps1 is left out so that
    OMM is the only thing that updates an OMM install.
    """
    def read(name):
        return release.read(top + name)

    installer = read('install.ps1').decode('utf-8-sig')
    lists = [re.findall(r"'([\w.-]+\.lua)'", m) for m in re.findall(r'foreach \(\$m in ([^)]*)\)', installer)]
    modules = max(lists, key=len)     # the pilot's list, not the -ServerOnly one
    files = {
        f'{MOD}/bin/armatak_sadl.dll': read('out/armatak_sadl.dll'),
        f'{MOD}/bin/armatak_vdd.exe': read('out/armatak_vdd.exe'),
        f'{MOD}/Start-DCS-TGP.cmd': read('launcher/Start-DCS-TGP.cmd'),
        f'{MOD}/Start-DCS-TGP.ps1': read('launcher/Start-DCS-TGP.ps1'),
        f'{MOD}/monitor/ArmaTAK-TGP.lua': read('monitor/ArmaTAK-TGP.lua'),
        f'{MOD}/ArmaTAK-SADL.example.lua': read('lua/ArmaTAK-SADL.example.lua'),
        f'{MOD}/docs/user-manual.md': read('docs/user-manual.md'),
        f'{MOD}/docs/user-manual.pdf': read('docs/user-manual.pdf'),
    }
    for m in modules:
        files[f'{MOD}/lua/{m}'] = read(f'lua/{m}')
    for h in HOOKS:
        files[f'Scripts/Hooks/{h}'] = read(f'lua/{h}')
    # The GPL and the notices of other people's code have to travel with each
    # copy. Releases up to 0.8.1 have neither file.
    for notice in ('LICENSE', 'THIRD-PARTY.md'):
        if top + notice in release.namelist():
            files[f'{MOD}/{notice}'] = read(notice)
    # Releases with the HELP tab: its scripts, and a marker that only an OMM
    # install has, so the gateway leaves updating to OMM.
    if top + 'launcher/Gateway-Tools.ps1' in release.namelist():
        for script in ('Gateway-Tools.ps1', 'Gateway-Lib.ps1'):
            files[f'{MOD}/{script}'] = read(f'launcher/{script}')
        files[f'{MOD}/installed-by-omm.txt'] = OMM_MARKER
    return files


def video_files(release, top):
    """The same for DCS Video Downlink: what install.ps1 copies from its zip."""
    def read(name):
        return release.read(top + name)

    names = [n[len(top):] for n in release.namelist() if n.startswith(top)]
    files = {
        f'{MOD}/bin/armatak_sadl.dll': read('out/armatak_sadl.dll'),
        f'{MOD}/bin/armatak_vdd.exe': read('out/armatak_vdd.exe'),
        f'{MOD}/Start-DCS-TGP.cmd': read('launcher/Start-DCS-TGP.cmd'),
        f'{MOD}/Start-DCS-TGP.ps1': read('launcher/Start-DCS-TGP.ps1'),
        f'{MOD}/monitor/ArmaTAK-TGP.lua': read('monitor/ArmaTAK-TGP.lua'),
        f'{MOD}/ArmaTAK-SADL.example.lua': read('lua/ArmaTAK-SADL.example.lua'),
        f'{MOD}/README.md': read('README.md'),
        f'{MOD}/LICENSE': read('LICENSE'),
        # under the full gateway's hook name, as install.ps1 does
        'Scripts/Hooks/armatak_sadl_hook.lua': read('lua/armatak_video_hook.lua'),
        f'{MOD}/installed-by-omm.txt': OMM_MARKER,
    }
    for n in names:
        if re.fullmatch(r'lua/armatak_\w+\.lua', n) and n != 'lua/armatak_video_hook.lua':
            files[f'{MOD}/{n}'] = read(n)
    if 'THIRD-PARTY.md' in names:
        files[f'{MOD}/THIRD-PARTY.md'] = read('THIRD-PARTY.md')
    return files


def build_package(zip_path, version, out_dir, note=''):
    video = is_video(zip_path)
    ident = f'{VIDEO_NAME if video else NAME}_v{version}'
    with zipfile.ZipFile(zip_path) as release:
        top = release_top(release)
        files = (video_files if video else installed_files)(release, top)

    description = (VIDEO_DESCRIPTION if video else DESCRIPTION).format(version=version)
    # A launcher that makes the desktop shortcut itself needs no such advice.
    if b'Add-FirstRunShortcut' in files[f'{MOD}/Start-DCS-TGP.ps1']:
        description = description.replace('(make a shortcut to it if you like).',
                                          '(the first start puts a shortcut on the desktop).')
    # ... and one that offers ffmpeg and the driver says so.
    if b'Install-MissingParts' in files[f'{MOD}/Start-DCS-TGP.ps1']:
        description = description.replace('Virtual Display Adapter. Start DCS with',
                                          'Virtual Display Adapter; it offers\nto install what is missing. Start DCS with')
    if note:
        description = description.replace('\n\n', f'\n\n{note}\n\n', 1)
    definition = ('<?xml version="1.0" encoding="UTF-8"?>\n<Open_Mod_Manager_Package>\n'
                  f'  <install>{ident}</install>\n  <category>{CATEGORY}</category>\n'
                  f'  <description>{escape(description)}</description>\n</Open_Mod_Manager_Package>\n')

    # OMM records folders from the zip, parents before children, and removes
    # the ones it made when they are empty again.
    folders = {'/'.join(p.split('/')[:i]) for p in files for i in range(1, p.count('/') + 1)}
    entries = {f'{ident}/': b''}
    entries.update({f'{ident}/{d}/': b'' for d in folders})
    entries.update({f'{ident}/{p}': d for p, d in files.items()})

    path = out_dir / f'{ident}.ozp'
    with zipfile.ZipFile(path, 'w') as package:
        for name in sorted(entries) + ['ModPack.xml']:
            info = zipfile.ZipInfo(name, date_time=(2020, 1, 1, 0, 0, 0))   # same input, same package
            info.compress_type = zipfile.ZIP_STORED if name.endswith('/') else zipfile.ZIP_DEFLATED
            info.external_attr = (0o40755 << 16 | 0x10) if name.endswith('/') else 0o100644 << 16
            package.writestr(info, entries.get(name, definition.encode() if name == 'ModPack.xml' else b''))
    return ident, path, description


def reference(ident, path, description):
    import xxhash   # only the repository needs it, not --package
    data = path.read_bytes()
    text = description.encode() + b'\x00'
    packed = base64.b64encode(zlib.compress(text, 9)).decode()
    return (f'    <mod ident={quoteattr(ident)} file={quoteattr(path.name)} bytes="{len(data)}" '
            f'xxhsum="{xxhash.xxh3_64(data).hexdigest()}" category="{CATEGORY}">\n'
            f'      <description bytes="{len(text)}">data:application/octet-stream;base64,{packed}</description>\n'
            '    </mod>\n')


def index_page(url, packages, note=''):
    rows = ''.join(f'<li><a href="files/{html.escape(p.name)}">{html.escape(p.name)}</a></li>'
                   for p in packages) or '<li>No release is published yet.</li>'
    return f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{TITLE}: Open Mod Manager repository</title>
<style>body{{font:16px/1.5 system-ui,sans-serif;max-width:40em;margin:2em auto;padding:0 1em}}
code{{background:#eee;padding:0 .3em}}</style></head><body>
<h1>{TITLE}</h1>
<p>A repository for <a href="https://github.com/iquercorb/OpenModMan/releases">Open Mod Manager</a>.</p>
<ol>
<li>In Open Mod Manager, make a channel whose target is your DCS folder in Saved Games
(for example <code>C:\\Users\\you\\Saved Games\\DCS</code>).</li>
<li>Choose <b>Add Repository</b>. Base: <code>{html.escape(url)}</code> Name: <code>default</code>.</li>
<li>With DCS closed, download <b>{NAME}</b> in Network Library, then select it in Local Library and press Install.</li>
</ol>
<p>If you installed it with <code>install.ps1</code> before, run <code>install.ps1 -Uninstall</code> first.
Your settings are kept.</p>
<p>To update, refresh the repository and download the newer version, then press Install in Local Library.
OMM removes the old one while it downloads.</p>
{f"<p><b>{html.escape(note)}</b></p>" if note else ""}
<h2>Packages</h2><ul>{rows}</ul>
</body></html>
"""


def setup_file(video):
    """The setup file to attach to a release: one source, and the video copy says so."""
    data = SETUP.read_bytes()
    if not video:
        return SETUP.name, data
    line = b"$edition = 'gateway'"
    assert data.count(line) == 1
    return 'DCS-Video-Downlink-Setup.cmd', data.replace(line, b"$edition = 'video'")


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('zips', nargs='*', type=Path, help='gateway release zips')
    ap.add_argument('--out', type=Path, required=True)
    ap.add_argument('--url', default='https://omm.clearedhot.ca', help='where the folder will be served')
    ap.add_argument('--package', action='store_true',
                    help='write only the OMM package and the setup file, to attach to a release')
    ap.add_argument('--empty', action='store_true', help='publish a repository with no packages')
    ap.add_argument('--unsigned', action='store_true', help='local tests only: do not check signatures')
    ap.add_argument('--note', default='', help='shown to pilots, e.g. that a release has not been flown')
    args = ap.parse_args(argv)
    if bool(args.zips) == args.empty:
        ap.error('give one or more release zips, or --empty')

    # Check every signature before writing anything.
    keys = release_keys()
    releases = []
    for z in args.zips:
        if args.unsigned:
            m = re.search(r'v(\d+(?:\.\d+)+)', z.name)
            if not m:
                raise SystemExit(f'no version in the file name: {z.name}')
            releases.append((z, m.group(1)))
        else:
            releases.append((z, check_signature(z, keys)))

    if args.package:
        if not releases:
            ap.error('--package needs a release zip')
        args.out.mkdir(parents=True, exist_ok=True)
        for z, v in releases:
            ident, path, _ = build_package(z, v, args.out, args.note)
            name, data = setup_file(is_video(z))
            (args.out / name).write_bytes(data)
            print(f'{path}\n{args.out / name}' + ('\nUNSIGNED, do not publish' if args.unsigned else ''))
        return

    files = args.out / 'files'
    if files.exists():
        shutil.rmtree(files)
    files.mkdir(parents=True)
    built = [build_package(z, v, files, args.note) for z, v in releases]
    refs = ''.join(reference(*b) for b in built)
    repo_id = uuid.uuid5(uuid.NAMESPACE_URL, args.url)
    (args.out / 'default.xml').write_text(
        '<?xml version="1.0" encoding="UTF-8"?>\n<Open_Mod_Manager_Repository>\n'
        f'  <uuid>{repo_id}</uuid>\n  <title>{TITLE}</title>\n  <downpath>files/</downpath>\n'
        f'  <references count="{len(built)}">\n{refs}  </references>\n</Open_Mod_Manager_Repository>\n',
        encoding='utf-8', newline='\n')
    (args.out / 'index.html').write_text(index_page(args.url, [b[1] for b in built], args.note),
                                         encoding='utf-8', newline='\n')
    print(f'{args.out}: {len(built)} package(s)' + (' UNSIGNED, do not publish' if args.unsigned and built else ''))


if __name__ == '__main__':
    sys.exit(main())
