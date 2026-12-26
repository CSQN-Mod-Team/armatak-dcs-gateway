"""Fake ArmaTAK bridge: sends cas_request JSON to the DCS gateway mod and
prints the cas_status / cas_response replies.

usage:
  python fake_bridge.py [--unit "Hog 1-1"] [--lat 42.1667 --lon 42.5]
                        [--gateway 127.0.0.1:17200] [--reply-port 17201]
                        [--count 1] [--interval 20] [--wait 120] [--roster]
Exit code 0 if every request was delivered (and, with --expect-response,
answered with WILCO/CANTCO/ACKNOWLEDGED), 1 otherwise.

--roster sends no 9-line: it asks a SADL hub for its jet list the way ArmaTAK
does, prints every roster datagram for --wait seconds, and exits 0 if any came.
"""
import argparse, json, pathlib, socket, sys, time, uuid

p = argparse.ArgumentParser()
p.add_argument('--unit', default=None, help='recipient.dcs_unit (default: none = broadcast)')
p.add_argument('--lat', type=float, default=42.1666667)
p.add_argument('--lon', type=float, default=42.5)
p.add_argument('--gateway', default='127.0.0.1:17200')
p.add_argument('--reply-port', type=int, default=17201)
p.add_argument('--count', type=int, default=1)
p.add_argument('--interval', type=float, default=20)
p.add_argument('--wait', type=float, default=60, help='seconds to wait for replies after the last send')
p.add_argument('--expect-response', action='store_true')
p.add_argument('--roster', action='store_true')
a = p.parse_args()

ghost, gport = a.gateway.rsplit(':', 1)
rx = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
rx.bind(('0.0.0.0', a.reply_port))
rx.settimeout(0.5)
tx = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)


FIXTURES = pathlib.Path(__file__).parent / 'fixtures' / 'dcs' / 'requests'


def request(n):
    """ArmaTAK's own cas_request (docs/WIRE.md), with this run's values."""
    rid = str(uuid.uuid4())
    name = 'cas_request_direct' if a.unit else 'cas_request_broadcast'
    msg = json.loads((FIXTURES / (name + '.json')).read_text(encoding='utf-8'))
    msg.pop('reply_to')                      # listen on --reply-port
    msg.update(id=rid, source='127.0.0.1', received_ms=int(time.time() * 1000), coord_frame='wgs84')
    if a.unit:
        msg['recipient'] = {'dcs_unit': a.unit, 'contact_uid': 'DCS-' + a.unit.replace(' ', '_'), 'callsign': 'HOG'}
    msg['nineline'].update(uid=rid, callsign='TGT.FAKE.%d' % n, lat='%.7f' % a.lat, lon='%.7f' % a.lon,
                           hae='120', heading='%d' % ((90 + 30 * n) % 360), distance='5.0', distance_m='9260.0',
                           description='Fake bridge %d: 2 BTR in treeline' % n, sender='FAKE-JTAC')
    return rid, json.dumps(msg).encode()


if a.roster:
    ask = json.dumps({'type': 'dl_message', 'version': 1, 'kind': 'subscribe', 'roster': True,
                      'reply_to': 'source'}).encode()
    got, end, due = 0, time.time() + a.wait, 0.0
    tx.settimeout(0.5)      # "reply_to": "source": answers come back to the sending port
    while time.time() < end:
        if time.time() >= due:
            due = time.time() + 20
            tx.sendto(ask, (ghost, int(gport)))
        try:
            m = json.loads(tx.recvfrom(65535)[0])
        except (socket.timeout, ValueError, ConnectionResetError):
            continue
        if m.get('type') == 'roster':
            got += 1
            print(json.dumps(m), flush=True)
    print('RESULT', 'PASS' if got else 'FAIL')
    sys.exit(0 if got else 1)

ids = {}
deadline = time.time()
for n in range(1, a.count + 1):
    rid, data = request(n)
    ids[rid] = {'status': None, 'response': None}
    tx.sendto(data, (ghost, int(gport)))
    print('sent %s (%d bytes)' % (rid, len(data)), flush=True)
    end = time.time() + (a.interval if n < a.count else a.wait)
    while time.time() < end:
        try:
            d, src = rx.recvfrom(65535)
        except socket.timeout:
            if all(v['status'] and (v['response'] or not a.expect_response) for v in ids.values()) and n == a.count:
                break
            continue
        try:
            m = json.loads(d)
        except ValueError:
            print('non-JSON reply from %s: %r' % (src, d[:80])); continue
        print('reply from %s: %s' % (src[0], json.dumps(m)), flush=True)
        e = ids.get(m.get('id'))
        if e is None:
            continue
        if m.get('type') == 'cas_status':
            e['status'] = m.get('status')
        elif m.get('type') == 'cas_response':
            e['response'] = m.get('response')

ok = all(v['status'] == 'delivered' and (v['response'] or not a.expect_response) for v in ids.values())
for rid, v in ids.items():
    print('%s status=%s response=%s' % (rid, v['status'], v['response']))
print('RESULT', 'PASS' if ok else 'FAIL')
sys.exit(0 if ok else 1)
