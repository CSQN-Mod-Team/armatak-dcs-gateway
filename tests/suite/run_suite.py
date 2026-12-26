"""ArmaTAK DCS gateway test suite: one command that checks the gateway against the
DCS version installed on this PC. See tests\\suite\\README.md.

  python tests\\suite\\run_suite.py                       # static + offline + in-game, all aircraft
  python tests\\suite\\run_suite.py --stages static,offline
  python tests\\suite\\run_suite.py --stages ingame --aircraft hornet,viper
  python tests\\suite\\run_suite.py --stages tgp            # TGP video (changes display settings for the run)

Stages
  static   every DCS function the DLL looks up by name is still exported (no DCS needed)
  offline  build (when out\\ is missing or --build) and every tests\\test_*.lua on DCS's
           own lua.dll, the hub tests and the launcher test (no DCS needed)
  ingame   per aircraft: starts DCS, hosts tests\\suite\\armatak_suite.miz, takes the
           slot, drives the composer, sends a 9-line over UDP, a CoT 9-line and a JTAC
           position, reads the jet's own position back, then closes DCS
  tgp      A-10C II through the "DCS - TGP stream" launcher: START STREAM, stream stays up

It tests the gateway that is INSTALLED in Saved Games\\DCS (run install.ps1 first to
test a checkout). It refuses to start while DCS is running or while
Saved Games\\DCS\\dcs_in_use.txt exists. Results: tests\\suite\\results\\<time>\\report.md
and report.json; exit code 0 when nothing failed.
"""
import argparse
import glob
import json
import math
import os
import re
import shutil
import socket
import struct
import subprocess
import sys
import time
import uuid
from datetime import datetime, timedelta, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, '..', '..'))
GROUP, COT_PORT = '239.2.3.1', 6969

# name -> unit id in armatak_suite.miz, unit name, DCS type, datalink
AIRCRAFT = {
    'a10c': dict(unit=1, name='Player', type='A-10C_2', link='SADL'),
    'hornet': dict(unit=11, name='Suite Hornet', type='FA-18C_hornet', link='L16'),
    'viper': dict(unit=12, name='Suite Viper', type='F-16C_50', link='L16'),
    'apache': dict(unit=13, name='Suite Apache', type='AH-64D_BLK_II', link='IDM'),
}


class Report:
    def __init__(self):
        self.rows = []      # (stage, id, state, detail)

    def add(self, stage, cid, state, detail=''):
        if state is True:
            state = 'PASS'
        elif state is False or state is None:
            state = 'FAIL'
        detail = re.sub(r'\s+', ' ', str(detail)).strip()
        self.rows.append((stage, cid, state, detail))
        print('%-5s %-8s %-28s %s' % (state, stage, cid, detail[:200]), flush=True)

    def count(self, state):
        return sum(1 for r in self.rows if r[2] == state)


def read(path, default=''):
    try:
        with open(path, encoding='utf-8', errors='replace') as f:
            return f.read()
    except OSError:
        return default


def save(path, text):
    with open(path, 'w') as f:
        f.write(text)


def dcs_running():
    out = subprocess.run(['tasklist', '/FI', 'IMAGENAME eq DCS.exe', '/NH'], capture_output=True, text=True).stdout
    return 'DCS.exe' in out


def find_dcs():
    try:
        import winreg
        for key in (r'Software\Eagle Dynamics\DCS World', r'Software\Eagle Dynamics\DCS World OpenBeta'):
            try:
                with winreg.OpenKey(winreg.HKEY_CURRENT_USER, key) as k:
                    p = winreg.QueryValueEx(k, 'Path')[0]
                    if os.path.isdir(p):
                        return p
            except OSError:
                pass
    except ImportError:
        pass
    return None


def run(cmd, cwd=None, timeout=600, env=None):
    try:
        p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, errors='replace', timeout=timeout, env=env)
        return p.returncode, (p.stdout or '') + (p.stderr or '')
    except subprocess.TimeoutExpired as e:
        return -1, 'TIMEOUT after %d s\n%s' % (timeout, (e.stdout or b'').decode(errors='replace') if isinstance(e.stdout, bytes) else (e.stdout or ''))
    except OSError as e:
        return -1, str(e)


# ------------------------------------------------------------------ preflight
def preflight(a, rep):
    cfg = read(os.path.join(a.dcs, 'autoupdate.cfg'))
    m = re.search(r'"version":\s*"([^"]+)"', cfg)
    a.dcs_version = m.group(1) if m else 'unknown'
    rep.add('setup', 'dcs_version', 'INFO', '%s in %s' % (a.dcs_version, a.dcs))
    dll = os.path.join(a.sg, 'Mods', 'tech', 'ArmaTAK-SADL', 'bin', 'armatak_sadl.dll')
    hook = os.path.join(a.sg, 'Scripts', 'Hooks', 'armatak_sadl_hook.lua')
    if os.path.exists(dll) and os.path.exists(hook):
        rep.add('setup', 'gateway_installed', 'INFO', 'armatak_sadl.dll %d bytes, %s' % (
            os.path.getsize(dll), datetime.fromtimestamp(os.path.getmtime(dll)).strftime('%Y-%m-%d %H:%M')))
        return True
    rep.add('setup', 'gateway_installed', False, 'not found in %s (run install.ps1)' % a.sg)
    return False


# --------------------------------------------------------------------- static
def stage_static(a, rep):
    out = os.path.join(a.out, 'exports.json')
    rc, txt = run([sys.executable, '-I', os.path.join(HERE, 'check_dcs_exports.py'), a.dcs, '--json', out])
    open(os.path.join(a.out, 'exports.txt'), 'w').write(txt)
    try:
        res = json.load(open(out))
    except (OSError, ValueError):
        rep.add('static', 'dcs_exports', False, txt[-300:]); return
    miss = [s['symbol'] for s in res['symbols'] if not s['found_in']]
    rep.add('static', 'dcs_exports', rc == 0, '%d of %d DCS functions found%s%s' % (
        len(res['symbols']) - len(miss), len(res['symbols']), ('; missing: ' + ', '.join(miss)) if miss else '',
        ('; missing DLLs: ' + ', '.join(res['missing_dlls'])) if res['missing_dlls'] else ''))


# -------------------------------------------------------------------- offline
def stage_offline(a, rep):
    outd = os.path.join(REPO, 'out')
    host = os.path.join(outd, 'lua_host.exe')
    if a.build or not os.path.exists(host) or not os.path.exists(os.path.join(outd, 'armatak_sadl.dll')):
        rc, txt = run(['cmd', '/c', os.path.join(REPO, 'build.cmd')], cwd=REPO, timeout=900)
        save(os.path.join(a.out, 'build.txt'), txt)
        rep.add('offline', 'build', rc == 0 and 'build ok' in txt, txt.strip().splitlines()[-1] if txt.strip() else 'no output')
        if rc != 0:
            return
    for d in ('bin-mt', 'bin'):
        lua = os.path.join(a.dcs, d, 'lua.dll')
        if os.path.exists(lua):
            shutil.copy2(lua, os.path.join(outd, 'lua.dll'))
            rep.add('offline', 'lua_dll', 'INFO', 'tests run on %s' % lua)
            break
    else:
        rep.add('offline', 'lua_dll', False, 'lua.dll not found under ' + a.dcs); return
    skip = {'test_ws_live.lua', 'test_e2e_offline.lua'}   # need a live hub / a person with fake_bridge.py
    # Every test is told where DCS is. test_hub_server_socket needs DCS's own
    # LuaSocket: told the folder, it fails when LuaSocket is not in it; left to
    # guess, it skips. And a test that skipped did not run, so it has not passed.
    env = dict(os.environ, DCS_DIR=a.dcs)
    for t in sorted(glob.glob(os.path.join(REPO, 'tests', 'test_*.lua'))):
        name = os.path.basename(t)
        if name in skip:
            continue
        rc, txt = run([host, os.path.join('tests', name), '.'], cwd=REPO, timeout=300, env=env)
        save(os.path.join(a.out, name + '.txt'), txt)
        last = [l for l in txt.strip().splitlines() if l.strip()][-1:] or ['no output']
        fails = [l for l in txt.splitlines() if re.match(r'\s*FAIL\b', l)]
        skipped = re.search(r'\bskipped\b', last[0]) is not None
        rep.add('offline', name, rc == 0 and not skipped, last[0] + ((' | ' + ' | '.join(fails[:3])) if fails else ''))
    rc, txt = run([sys.executable, '-m', 'unittest', 'test_hub', 'test_tak_server', 'test_integration'],
                  cwd=os.path.join(REPO, 'hub'), timeout=600)
    save(os.path.join(a.out, 'hub_tests.txt'), txt)
    rep.add('offline', 'hub_tests', rc == 0, ' '.join(txt.strip().splitlines()[-3:]))
    rc, txt = run(['powershell', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', os.path.join(REPO, 'tests', 'test_launcher.ps1')],
                  cwd=REPO, timeout=600)
    save(os.path.join(a.out, 'test_launcher.txt'), txt)
    rep.add('offline', 'test_launcher.ps1', rc == 0, ' '.join(txt.strip().splitlines()[-2:]))


# --------------------------------------------------------------------- in-game
def iso(t):
    return t.strftime('%Y-%m-%dT%H:%M:%S.') + '%03dZ' % (t.microsecond // 1000)


def offset(lat, lon, dist_m, bearing_deg):
    r = 6371000.0
    b, la, lo = math.radians(bearing_deg), math.radians(lat), math.radians(lon)
    d = dist_m / r
    la2 = math.asin(math.sin(la) * math.cos(d) + math.cos(la) * math.sin(d) * math.cos(b))
    lo2 = lo + math.atan2(math.sin(b) * math.sin(d) * math.cos(la), math.cos(d) - math.sin(la) * math.sin(la2))
    return math.degrees(la2), math.degrees(lo2)


def mcast_rx():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(('', COT_PORT))
    s.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, struct.pack('4s4s', socket.inet_aton(GROUP), socket.inet_aton('0.0.0.0')))
    s.settimeout(1.0)
    return s


def mcast_tx():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
    s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 1)
    s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_LOOP, 1)
    return s


def wait_ownship(timeout):
    """The gateway's own-jet CoT (uid DCS-...): (lat, lon, xml) or None."""
    s = mcast_rx()
    end = time.time() + timeout
    try:
        while time.time() < end:
            try:
                data, _ = s.recvfrom(65535)
            except socket.timeout:
                continue
            t = data.decode(errors='replace')
            if 'uid="DCS-' in t and '<point' in t and '.TGP"' not in t and '.SPI' not in t:
                return float(t.split('lat="', 1)[1].split('"', 1)[0]), float(t.split('lon="', 1)[1].split('"', 1)[0]), t
    finally:
        s.close()
    return None


def send_nineline(unit, lat, lon, tag, wait, want_response=False, on_delivered=None):
    """A cas_request to the gateway's UDP port, as ArmaTAK sends it. -> (status, response, reason)"""
    rx = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    rx.bind(('0.0.0.0', 17201))
    rx.settimeout(0.5)
    tx = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    rid = str(uuid.uuid4())
    msg = {
        'type': 'cas_request', 'version': 1, 'id': rid, 'via': 'direct', 'source': '127.0.0.1', 'coord_frame': 'wgs84',
        'received_ms': int(time.time() * 1000),
        'recipient': {'dcs_unit': unit, 'contact_uid': 'suite', 'callsign': 'SUITE'}, 'dest': None,
        'nineline': {
            'uid': rid, 'callsign': 'TGT.SUITE.' + tag, 'lat': '%.7f' % lat, 'lon': '%.7f' % lon, 'hae': '120',
            'type_of_control': '2', 'method_of_attack': 'BOT', 'ip_name': 'Hammer', 'heading': '090', 'distance': '9260',
            'description': 'Suite %s: 2 BTR in treeline' % tag, 'mark_type': '2', 'laser_code': '1688',
            'egress_name': 'Home', 'egress_heading': '270', 'egress_pull': 'L Pull', 'sender': 'SUITE-JTAC', 'munition': 'GBU-12',
        },
    }
    tx.sendto(json.dumps(msg).encode(), ('127.0.0.1', 17200))
    status = response = reason = None
    told = False
    end = time.time() + wait
    try:
        while time.time() < end:
            try:
                d, _ = rx.recvfrom(65535)
            except socket.timeout:
                continue
            try:
                m = json.loads(d)
            except ValueError:
                continue
            if m.get('id') != rid:
                continue
            if m.get('type') == 'cas_status':
                status, reason = m.get('status'), m.get('reason')
                if status == 'delivered' and on_delivered and not told:
                    told = True
                    on_delivered()
                if not want_response or status != 'delivered':
                    break
            elif m.get('type') == 'cas_response':
                response = m.get('response')
                break
    finally:
        rx.close(); tx.close()
    return status, response, reason


def jtac_sa(lat, lon):
    now = datetime.now(timezone.utc)
    return ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?><event version="2.0" uid="ANDROID-suitejtac0001" type="a-f-G-U-C" '
            'how="m-g" time="%s" start="%s" stale="%s"><point lat="%.7f" lon="%.7f" hae="500.0" ce="5.0" le="5.0"/><detail>'
            '<takv os="34" version="5.2.0" device="SUITE" platform="ATAK-CIV"/><contact endpoint="*:-1:stcp" callsign="SUITEJTAC"/>'
            '<uid Droid="SUITEJTAC"/><__group role="Forward Observer" name="Cyan"/><status battery="90"/><track course="0.0" speed="0.00"/>'
            '</detail></event>' % (iso(now), iso(now), iso(now + timedelta(seconds=60)), lat, lon)).encode()


def fixtures():
    fx = {}
    for line in read(os.path.join(REPO, 'tests', 'fixtures', 'cot-hex.txt')).splitlines():
        p = line.split()
        if len(p) == 2:
            try:
                fx[p[0]] = bytes.fromhex(p[1])
            except ValueError:
                pass
    return fx


class Game:
    """One DCS run with the suite hook."""

    def __init__(self, a, key, tgp=False):
        self.a, self.key, self.ac, self.tgp = a, key, AIRCRAFT[key], tgp
        self.dir = os.path.join(a.out, ('tgp_' if tgp else '') + key)
        os.makedirs(self.dir, exist_ok=True)
        sg = a.sg
        self.enable = os.path.join(sg, 'armatak_suite.enable')
        self.cmdf = os.path.join(sg, 'armatak_suite.cmd')
        self.hook = os.path.join(sg, 'Scripts', 'Hooks', 'zz_armatak_suite_hook.lua')
        self.slog = os.path.join(sg, 'Logs', 'armatak_suite.log')
        self.glog = os.path.join(sg, 'Logs', 'ArmaTAK-SADL.log')
        self.dlog = os.path.join(sg, 'Logs', 'dcs.log')
        self.lock = os.path.join(sg, 'dcs_in_use.txt')
        self.gcfg = os.path.join(sg, 'Config', 'ArmaTAK-SADL.lua')
        self.gcfg_orig = None
        self.mes = os.path.join(sg, 'MissionEditor', 'settings.lua')
        self.mes_orig = None
        self.addrf = os.path.join(sg, 'Config', 'ArmaTAK-TGP-address.txt')
        self.addr_orig = None
        self.t0 = time.time()
        self.proc = None

    def start(self):
        a = self.a
        miz = os.path.join(a.sg, 'Missions', 'armatak_suite.miz')
        os.makedirs(os.path.dirname(miz), exist_ok=True)
        shutil.copy2(a.miz, miz)
        open(self.lock, 'w').write('ArmaTAK gateway test suite (%s), started %s\n' % (self.key, datetime.now().isoformat()))
        for p in (self.cmdf, self.slog):
            if os.path.exists(p):
                os.remove(p)
        # start the gateway log afresh so its lines are this run's
        if os.path.exists(self.glog):
            shutil.copy2(self.glog, self.glog + '.before-suite')
            os.remove(self.glog)
        open(self.enable, 'w').write('miz=%s\nunit=%d\nside=2\nsettle=%d\nmax=%d\n' % (miz, self.ac['unit'], a.settle, a.max_s))
        shutil.copy2(os.path.join(HERE, 'suite_hook.lua'), self.hook)
        if a.sadl_tap and self.key == 'a10c' and os.path.exists(self.gcfg):
            # diagnostics for this run only: log what DCS itself sends the jet's SADL
            self.gcfg_orig = open(self.gcfg, 'rb').read()
            open(self.gcfg, 'ab').write(b'\r\nsadl_tap = true  -- added by the test suite for one run\r\n')
        # the multiplayer "Do you know..." box covers the MFCDs in every screenshot: hide it for the run
        tip = b'["hideNewFlowPopupMenuAnnouncement"] = false'
        if os.path.exists(self.mes):
            body = open(self.mes, 'rb').read()
            if tip in body:
                self.mes_orig = body
                open(self.mes, 'wb').write(body.replace(tip, tip.replace(b'false', b'true')))
        if self.tgp and os.path.exists(self.addrf):
            # the pilot's own saved stream address: the address checks save and clear one
            self.addr_orig = open(self.addrf, 'rb').read()
            os.remove(self.addrf)
        self.t0 = time.time()
        if self.tgp:
            ps1 = os.path.join(a.sg, 'Mods', 'tech', 'ArmaTAK-SADL', 'Start-DCS-TGP.ps1')
            self.proc = subprocess.Popen(['powershell', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ps1])
        else:
            exe = os.path.join(a.dcs, 'bin-mt', 'DCS.exe')
            if not os.path.exists(exe):
                exe = os.path.join(a.dcs, 'bin', 'DCS.exe')
            self.proc = subprocess.Popen([exe, '--no-launcher'], cwd=os.path.dirname(exe))

    def wait_phase(self, name, timeout):
        end = time.time() + timeout
        seen_dcs = False
        while time.time() < end:
            txt = read(self.slog)
            if re.search(r'PHASE ' + name, txt):
                return True
            if 'PHASE timeout' in txt or 'PHASE exit' in txt:
                return False
            running = dcs_running()
            seen_dcs = seen_dcs or running
            if seen_dcs and not running:
                return False
            time.sleep(2)
        return False

    def cmd(self, line):
        # the hook opens this file twice a second: retry while it holds it
        for _ in range(40):
            try:
                with open(self.cmdf, 'a') as f:
                    f.write(line + '\n')
                return True
            except OSError:
                time.sleep(0.25)
        return False

    def wait_log(self, path, pattern, timeout):
        end = time.time() + timeout
        while time.time() < end:
            m = re.search(pattern, read(path))
            if m:
                return m
            time.sleep(1)
        return None

    def stop(self):
        self.cmd('exit')
        end = time.time() + 90
        while time.time() < end and dcs_running():
            time.sleep(2)
        if dcs_running():
            # only ever the DCS this suite started
            subprocess.run(['taskkill', '/F', '/IM', 'DCS.exe'], capture_output=True)
            time.sleep(5)
        if self.tgp and self.proc:
            try:
                self.proc.wait(timeout=120)     # the launcher puts the display settings back
            except subprocess.TimeoutExpired:
                pass

    def collect(self):
        a = self.a
        for p in (self.slog, self.glog, self.dlog, os.path.join(a.sg, 'Logs', 'ArmaTAK-TGP-ffmpeg.log')):
            if os.path.exists(p):
                shutil.copy2(p, self.dir)
        for d in ('ScreenShots', 'Screenshots'):
            for p in glob.glob(os.path.join(a.sg, d, 'suite_*')):
                if os.path.getmtime(p) >= self.t0:
                    try:
                        shutil.move(p, os.path.join(self.dir, os.path.basename(p)))
                    except OSError:
                        pass
        if self.mes_orig is not None:
            open(self.mes, 'wb').write(self.mes_orig)
            self.mes_orig = None
        if self.tgp:
            if os.path.exists(self.addrf):
                os.remove(self.addrf)
            if self.addr_orig is not None:
                open(self.addrf, 'wb').write(self.addr_orig)
                self.addr_orig = None
        if self.gcfg_orig is not None:
            open(self.gcfg, 'wb').write(self.gcfg_orig)
            self.gcfg_orig = None
        for p in (self.enable, self.cmdf, self.hook, self.lock):
            if os.path.exists(p):
                os.remove(p)


def hook_checks(rep, stage, slog):
    n = 0
    for m in re.finditer(r'CHECK (\S+) (PASS|FAIL|INFO) ?(.*)', slog):
        rep.add(stage, m.group(1), m.group(2), m.group(3)); n += 1
    return n


def log_checks(rep, stage, ac, glog, dlog, version):
    rep.add(stage, 'dcs_version_in_log', version in dlog if version != 'unknown' else 'INFO', (re.search(r'DCS/[\d.]+', dlog) or [''])[0])
    rep.add(stage, 'hook_armed', 'ARMATAK_SADL' in dlog and 'hook armed' in dlog, '')
    bad = [l for l in dlog.splitlines() if 'ARMATAK' in l and re.search(r'\bERROR\b|load failed', l)]
    rep.add(stage, 'no_gateway_errors_dcs_log', not bad, ' | '.join(bad[:3]))
    m = re.search(r'armatak_sadl (\S+) loaded', glog)
    rep.add(stage, 'dll_loaded', bool(m), m.group(0) if m else 'no "loaded" line in ArmaTAK-SADL.log')
    bad = [l for l in glog.splitlines() if re.search(r'frame error|spi error|video error| error: |FAILED', l)]
    rep.add(stage, 'no_errors_gateway_log', not bad, ' | '.join(bad[:3]))
    crash = re.search(r'# -------------- \d+-\d+ --------------|EXCEPTION_ACCESS_VIOLATION|C0000005', dlog)
    rep.add(stage, 'no_crash', not crash, crash.group(0) if crash else '')
    dead = re.search(r'event:type=(crash|pilot dead|dead),initiatorPilotName=[^,]*,t=([\d.]+)', dlog)
    rep.add(stage, 'aircraft_survived', not dead, 'the test aircraft was lost %s s into the mission (%s): later failures follow from that' % (dead.group(2), dead.group(1)) if dead else '')
    if ac['link'] == 'SADL':
        m = re.search(r'SADL found, joined=(\S+) own_tn=(\S+)', glog)
        rep.add(stage, 'sadl_found', bool(m) and m.group(1) == 'true', m.group(0) if m else 'no "SADL found" line')
        m = re.search(r'WILCO hook: (\S+) ?(.*)', glog)
        rep.add(stage, 'wilco_hook', bool(m) and m.group(1) == 'true', m.group(0) if m else 'no "WILCO hook" line')
        m = re.search(r'hooked processWilcoCantco at \S+ \(orig bytes ([^)]*)\)', glog)
        rep.add(stage, 'wilco_hook_bytes', 'INFO', m.group(1) if m else '')
        native = re.findall(r'SADL in: (K05\.01[^\n]*)', glog)
        if native or 'SADL tap:' in glog:
            rep.add(stage, 'native_eplrs_seen', 'INFO', '%d K05.01 from DCS itself%s' % (len(native), ', e.g. ' + native[0] if native else ''))
    if ac['link'] == 'L16':
        m = re.search(r'L16(?: marker)?: ?(?:send_msg hooks )?(\d+) (?:send_msg )?hook', glog) or re.search(r'L16 marker: send_msg hooks (\d+)', glog)
        rep.add(stage, 'l16_hooks', bool(m) and int(m.group(1)) >= 1, m.group(0) if m else 'no L16 hook line')
        ms = re.findall(r'L16 marker \S+: TN \d+ at \S+ \S+ -> (\S+) ?(.*)', glog)
        rep.add(stage, 'l16_marker_injected', bool(ms) and all(x[0] == 'true' for x in ms), '%d marker injection(s): %s' % (len(ms), ', '.join(sorted(set(x[0] + (' ' + x[1] if x[1] else '') for x in ms)))))
    if ac['link'] == 'IDM':
        ms = re.findall(r'IDM 9-line .*? -> (\S+) ?(.*)', glog)
        rep.add(stage, 'idm_9line_injected', bool(ms) and all(x[0] == 'true' for x in ms), '%d IDM 9-line(s): %s' % (len(ms), ', '.join(sorted(set(x[0] + ' ' + x[1] for x in ms)))))
        ps = re.findall(r'IDM point (\S+) -> .*?: (\S+)', glog)
        rep.add(stage, 'idm_points_injected', bool(ps) and all(x[1] == 'true' for x in ps), ', '.join('%s=%s' % x for x in ps))


def external(game, rep, stage):
    """Traffic from outside DCS, as ArmaTAK and ATAK send it."""
    ac = game.ac
    own = wait_ownship(25)
    rep.add(stage, 'own_position_cot_out', bool(own), ('%.5f %.5f' % own[:2]) if own else 'no CoT with uid DCS-... on %s:%d in 25 s' % (GROUP, COT_PORT))
    lat, lon = own[:2] if own else (42.0, 42.0)
    tlat, tlon = offset(lat, lon, 9000, 90)

    # 1. 9-line over UDP 17200, answered on 17201
    a10 = ac['link'] == 'SADL'

    def press_wilco():
        # A-10C II: with a new tasking the TAD offers WILCO on the left MFCD's OSB 19
        time.sleep(4)
        game.cmd('shot %s_tasking' % game.key)
        game.cmd('click 2 3019 1')
        time.sleep(0.5)
        game.cmd('click 2 3019 0')
    status, response, reason = send_nineline(ac['name'], tlat, tlon, 'UDP', 30 if a10 else 15, want_response=a10, on_delivered=press_wilco if a10 else None)
    rep.add(stage, 'udp_9line_delivered', status == 'delivered', 'status=%s%s' % (status, (' reason=' + str(reason)) if reason else ''))
    if a10:
        rep.add(stage, 'wilco_reply', 'PASS' if response == 'WILCO' else 'INFO',
                ('cas_response %s after an automatic OSB 19 press' % response) if response else
                'not confirmed: no answer to the automatic WILCO press (needs a pilot press)')
    # a 9-line for another unit must be ignored
    status2, _, _ = send_nineline('Nobody 9-9', tlat, tlon, 'OTHER', 5)
    rep.add(stage, 'udp_9line_other_unit_ignored', status2 is None, 'status=%s' % status2)

    # 2. a real ATAK CoT 9-line (recorded datagrams) on the SA multicast
    fx = fixtures()
    tx = mcast_tx()
    if 'cot-ip-HAMMER' in fx and 'cot-nineline' in fx:
        tx.sendto(fx['cot-ip-HAMMER'], (GROUP, COT_PORT)); time.sleep(1)
        tx.sendto(fx['cot-nineline'], (GROUP, COT_PORT))
        m = game.wait_log(game.glog, r'(link cot -> cas_request|cot 9-line \S+ not injected[^\n]*)', 12)
        if m and m.group(1).startswith('link cot'):
            rep.add(stage, 'cot_9line_translated', True, 'CoT 9-line became a cas_request')
        else:
            rep.add(stage, 'cot_9line_translated', 'INFO' if m else 'FAIL', m.group(1) if m else 'the gateway logged nothing for the CoT 9-line')
    else:
        rep.add(stage, 'cot_9line_translated', 'INFO', 'fixtures missing')

    # 3. JTAC position (ATAK self-SA): on the A-10C it becomes a ground PPLI on the TAD
    jlat, jlon = offset(lat, lon, 8000, 45)
    for _ in range(4):
        tx.sendto(jtac_sa(jlat, jlon), (GROUP, COT_PORT)); time.sleep(3)
    tx.close()
    if a10:
        m = game.wait_log(game.glog, r'EPLRS SUITEJTAC TN \S+: ([^\n]*)', 20)
        inj = re.search(r'EPLRS SUITEJTAC: [^\n]*', read(game.glog))
        rep.add(stage, 'jtac_ppli_injected', bool(inj) and 'FAILED' not in inj.group(0), inj.group(0) if inj else 'no "EPLRS SUITEJTAC" line')
        rep.add(stage, 'jtac_ppli_on_tad', bool(m) and 'in SADL store' in m.group(1) and 'on TAD true' in m.group(1), m.group(1) if m else 'no store/TAD check line')
    time.sleep(3)
    if game.key == 'a10c' and getattr(game.a, 'probe', None):
        # investigation aid: hook commands from a file, one a second ('sleep <s>' waits, 'shot <name>' works too)
        for line in read(game.a.probe).splitlines():
            line = line.strip()
            if line.startswith('sleep '):
                time.sleep(float(line.split()[1]))
            elif line and not line.startswith('#'):
                game.cmd(line)
                time.sleep(1.2)
        time.sleep(3)
        for m in re.finditer(r'PROBE ([^\n]*)', read(game.slog)):
            rep.add(stage, 'probe', 'INFO', m.group(1))
    game.cmd('shot %s_end' % game.key)
    game.cmd('lines')
    time.sleep(4)


def stage_ingame(a, rep, keys):
    for key in keys:
        stage = key
        if dcs_running():
            rep.add(stage, 'dcs_free', False, 'DCS is running: close it first'); return
        g = Game(a, key)
        try:
            g.start()
            if not g.wait_phase('in_cockpit', a.load_s):
                slog = read(g.slog)
                rep.add(stage, 'reached_cockpit', False, 'not in the cockpit after %d s; last: %s' % (a.load_s, ' | '.join(slog.strip().splitlines()[-3:])))
            else:
                m = re.search(r'PHASE in_cockpit (\S+)', read(g.slog))
                rep.add(stage, 'reached_cockpit', bool(m) and m.group(1) == g.ac['type'], 'type %s' % (m.group(1) if m else '?'))
                if g.wait_phase('external', a.settle + 240):
                    try:
                        external(g, rep, stage)
                    except OSError as e:
                        rep.add(stage, 'external_traffic', False, 'socket error: %s (is WinTAK or another tool holding the port?)' % e)
                else:
                    rep.add(stage, 'composer_steps_finished', False, 'the hook never reached the external phase')
        finally:
            g.stop()
            slog, glog, dlog = read(g.slog), read(g.glog), read(g.dlog)
            g.collect()
        hook_checks(rep, stage, slog)
        log_checks(rep, stage, g.ac, glog, dlog, a.dcs_version)
        time.sleep(8)


def ps(script, timeout=30):
    try:
        r = subprocess.run(['powershell', '-NoProfile', '-Command', script], capture_output=True, text=True, timeout=timeout)
        return (r.stdout or '').strip()
    except (OSError, subprocess.TimeoutExpired) as e:
        return 'error: %s' % e


def address_checks(g, rep, stage):
    """The TGP VIDEO tab's own stream address: the box, SAVE ADDRESS, CLEAR and Ctrl+V."""
    test = 'rtsp://suite-check.invalid:8554/suite-check'

    def ask(line, pattern):
        n0 = len(re.findall(pattern, read(g.slog)))
        g.cmd(line)
        end = time.time() + 12
        while time.time() < end:
            ms = list(re.finditer(pattern, read(g.slog)))
            if len(ms) > n0:
                return ms[-1]
            time.sleep(1)
        return None

    m = ask('addr show', r'ADDR show ([^\n]*)')
    rep.add(stage, 'address_box_present', bool(m) and all(k in m.group(1) for k in ('box=true', 'viewer=true', 'save=true', 'clear=true')),
            m.group(1) if m else 'no answer from the hook')
    time.sleep(2)
    g.cmd('shot tgp_tab')
    # paste: put the address on the clipboard, focus the box, press Ctrl+V in the DCS window
    old = ps('Get-Clipboard -Raw')
    ps("Set-Clipboard -Value '%s'" % test)
    ask('addr focus', r'ADDR focus ([^\n]*)')
    time.sleep(1)
    sent = ps("$w = New-Object -ComObject WScript.Shell; $p = Get-Process DCS -EA SilentlyContinue | select -First 1; "
              "if ($p -and $w.AppActivate($p.Id)) { Start-Sleep -Milliseconds 700; $w.SendKeys('^v'); 'sent' } else { 'DCS window not activated' }")
    time.sleep(2)
    m = ask('addr read', r'ADDR read \[([^\n]*)\]')
    got = m.group(1) if m else None
    rep.add(stage, 'address_paste_ctrl_v', True if got == test else 'INFO',
            'the pasted text arrived in the box' if got == test
            else 'not confirmed: keys %s, box holds [%s] (a synthetic Ctrl+V may not reach DCS)' % (sent, got))
    g.cmd('shot tgp_pasted')
    if old and not old.startswith('error:') and "'@" not in old:
        ps("Set-Clipboard -Value @'\n%s\n'@" % old)
    else:
        ps('Set-Clipboard -Value $null')
    m = ask('addr save ' + test, r'ADDR save (\S+) note=\[([^\]]*)\] address=([^\n]*)')
    saved = read(g.addrf)
    rep.add(stage, 'address_save', bool(m) and m.group(1) == 'true' and 'from=window' in m.group(3) and 'host=suite-check.invalid' in saved,
            ('%s; %s; file: %s' % (m.group(2), m.group(3), ' '.join(saved.split()))) if m else 'no answer from the hook')
    time.sleep(2)
    g.cmd('shot tgp_saved')
    m = ask('addr save not-an-address', r'ADDR save (\S+) note=\[([^\]]*)\] address=([^\n]*)')
    rep.add(stage, 'address_bad_refused', bool(m) and m.group(1) == 'false', m.group(2) if m else 'no answer from the hook')
    m = ask('addr clear', r'ADDR clear (\S+) note=\[([^\]]*)\] address=([^\n]*)')
    rep.add(stage, 'address_clear', bool(m) and m.group(1) == 'true' and 'from=window' not in m.group(3) and not os.path.exists(g.addrf),
            ('%s; %s' % (m.group(2), m.group(3))) if m else 'no answer from the hook')
    time.sleep(2)
    g.cmd('shot tgp_cleared')
    time.sleep(2)


def stage_tgp(a, rep):
    stage = 'tgp'
    if dcs_running():
        rep.add(stage, 'dcs_free', False, 'DCS is running: close it first'); return
    ps1 = os.path.join(a.sg, 'Mods', 'tech', 'ArmaTAK-SADL', 'Start-DCS-TGP.ps1')
    if not os.path.exists(ps1):
        rep.add(stage, 'launcher_installed', False, ps1 + ' missing (the installed build has no TGP video)'); return
    g = Game(a, 'a10c', tgp=True)
    try:
        g.start()
        ok = g.wait_phase('in_cockpit', a.load_s + 60)
        rep.add(stage, 'reached_cockpit', ok, '')
        if ok and g.wait_phase('external', a.settle + 240):
            m = re.search(r'w: ?(\d+) h: ?(\d+)', read(g.dlog))
            rep.add(stage, 'dcs_window', 'INFO', m.group(0) if m else '')
            address_checks(g, rep, stage)
            g.cmd('tgp on')
            time.sleep(25)
            g.cmd('tgp status')
            m1 = g.wait_log(g.slog, r'TGP enabled=(\S+) supported=(\S+) streaming=(\S+) seconds=(\S+) dead=(\S+) why=([^\n]*)', 10)
            rep.add(stage, 'stream_started', bool(m1) and m1.group(3) == 'true', m1.group(0) if m1 else 'no status')
            time.sleep(30)
            g.cmd('tgp status')
            time.sleep(4)
            ms = re.findall(r'TGP enabled=(\S+) supported=(\S+) streaming=(\S+) seconds=(\S+) dead=(\S+)', read(g.slog))
            rep.add(stage, 'stream_still_up_after_30s', len(ms) >= 2 and ms[-1][2] == 'true' and ms[-1][4] != 'true', str(ms[-1]) if ms else '')
            m = re.search(r'video: streaming [^\n]*', read(g.glog))
            rep.add(stage, 'ffmpeg_command', 'INFO', m.group(0)[:160] if m else 'no "video: streaming" line')
            g.cmd('shot tgp_streaming')
            g.cmd('tgp off')
            time.sleep(5)
    finally:
        g.stop()
        ff = read(os.path.join(a.sg, 'Logs', 'ArmaTAK-TGP-ffmpeg.log'))
        glog, dlog = read(g.glog), read(g.dlog)
        g.collect()
    rep.add(stage, 'ffmpeg_log_clean', not re.search(r'(?i)error|failed', ff), ' | '.join(ff.strip().splitlines()[-2:]))
    rest = os.path.join(a.sg, 'Mods', 'tech', 'ArmaTAK-SADL', 'tgp-restore.json')
    rep.add(stage, 'display_settings_restored', not os.path.exists(rest), 'tgp-restore.json still there' if os.path.exists(rest) else '')
    log_checks(rep, stage, g.ac, glog, dlog, a.dcs_version)


# ---------------------------------------------------------------------- report
def write_report(a, rep, started):
    stages = []
    for r in rep.rows:
        if r[0] not in stages:
            stages.append(r[0])
    fails = rep.count('FAIL')
    md = ['# ArmaTAK gateway test suite', '',
          '- DCS: %s (%s)' % (a.dcs_version, a.dcs),
          '- Run: %s, %d min' % (started.strftime('%Y-%m-%d %H:%M'), round((datetime.now() - started).total_seconds() / 60)),
          '- Result: **%s** (%d passed, %d failed, %d for information)' % ('PASS' if fails == 0 else 'FAIL', rep.count('PASS'), fails, rep.count('INFO')), '']
    for st in stages:
        rows = [r for r in rep.rows if r[0] == st]
        md += ['## %s: %d passed, %d failed' % (st, sum(1 for r in rows if r[2] == 'PASS'), sum(1 for r in rows if r[2] == 'FAIL')), '',
               '| Check | Result | Detail |', '|---|---|---|']
        md += ['| %s | %s | %s |' % (r[1], r[2], r[3].replace('|', '/')[:300]) for r in rows]
        md.append('')
    open(os.path.join(a.out, 'report.md'), 'w', encoding='utf-8').write('\n'.join(md))
    json.dump({'dcs_version': a.dcs_version, 'started': started.isoformat(), 'ok': fails == 0,
               'checks': [dict(stage=r[0], id=r[1], state=r[2], detail=r[3]) for r in rep.rows]},
              open(os.path.join(a.out, 'report.json'), 'w'), indent=1)
    print('\nRESULT %s: %d passed, %d failed, %d info. Report: %s' % ('PASS' if fails == 0 else 'FAIL', rep.count('PASS'), fails,
                                                                  rep.count('INFO'), os.path.join(a.out, 'report.md')))
    return fails


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('--dcs', default=None, help='DCS install folder (default: from the registry)')
    p.add_argument('--saved-games', dest='sg', default=os.path.join(os.path.expanduser('~'), 'Saved Games', 'DCS'))
    p.add_argument('--stages', default='static,offline,ingame')
    p.add_argument('--aircraft', default='a10c,hornet,viper,apache')
    p.add_argument('--miz', default=os.path.join(HERE, 'armatak_suite.miz'))
    p.add_argument('--out', default=None)
    p.add_argument('--build', action='store_true', help='run build.cmd even when out\\ already has a build')
    p.add_argument('--sadl-tap', dest='sadl_tap', action='store_true',
                   help='A-10C run only: turn on the gateway\'s sadl_tap for the run, to compare DCS\'s own ground PPLIs with the injected one')
    p.add_argument('--probe', default=None, help='file of hook commands to run in the A-10C after the standard checks')
    p.add_argument('--settle', type=int, default=45, help='mission seconds before the first send')
    p.add_argument('--load-s', dest='load_s', type=int, default=600, help='seconds allowed from starting DCS to the cockpit')
    p.add_argument('--max-s', dest='max_s', type=int, default=900, help='the hook closes DCS after this long')
    a = p.parse_args()
    a.dcs = a.dcs or find_dcs()
    if not a.dcs or not os.path.isdir(a.dcs):
        print('DCS install not found: pass --dcs "D:\\DCS World"'); return 2
    started = datetime.now()
    a.out = a.out or os.path.join(HERE, 'results', started.strftime('%Y%m%d-%H%M%S'))
    os.makedirs(a.out, exist_ok=True)
    stages = [s.strip() for s in a.stages.split(',') if s.strip()]
    keys = [k.strip() for k in a.aircraft.split(',') if k.strip()]
    for k in keys:
        if k not in AIRCRAFT:
            print('unknown aircraft %s (choose from %s)' % (k, ', '.join(AIRCRAFT))); return 2
    rep = Report()
    installed = preflight(a, rep)
    if 'static' in stages:
        stage_static(a, rep)
    if 'offline' in stages:
        stage_offline(a, rep)
    live = [s for s in stages if s in ('ingame', 'tgp')]
    if live:
        lock = os.path.join(a.sg, 'dcs_in_use.txt')
        if not installed:
            pass
        elif dcs_running():
            rep.add('setup', 'dcs_free', False, 'DCS is running: in-game stages skipped')
        elif os.path.exists(lock):
            rep.add('setup', 'dcs_free', False, 'locked by: ' + read(lock).strip())
        else:
            if 'ingame' in live:
                stage_ingame(a, rep, keys)
            if 'tgp' in live:
                stage_tgp(a, rep)
    return 1 if write_report(a, rep, started) else 0


if __name__ == '__main__':
    sys.exit(main())
