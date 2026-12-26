"""Sends composer dl_message JSON to the SADL gateway over UDP, the way the
in-game composer would, and prints the dl_status / cas_response replies.
Handy for checking the J28.2 text, J12.0, J3.5 / J12.6 and drop handling in
the jet without a second player.

usage:
  python fake_composer.py --unit "Hog 1-1" text "CLEARED HOT" "PUSH"
  python fake_composer.py --unit "Hog 1-1" mission --lat 42.0833 --lon 42.6667 [--text "SA-8"]
  python fake_composer.py --unit "Hog 1-1" point --id T1 --lat 42.08 --lon 42.67 [--format J12.6] [--label ZSU]
  python fake_composer.py --unit "Hog 1-1" drop [--id T1]
Exit code 0 if the gateway answered "delivered", 1 otherwise.
"""
import argparse, json, socket, sys, time, uuid

p = argparse.ArgumentParser()
p.add_argument('--unit', required=True, help="the pilot's DCS unit name")
p.add_argument('--from', dest='sender', default='FAKE-JTAC')
p.add_argument('--gateway', default='127.0.0.1:17200')
p.add_argument('--reply-port', type=int, default=17201)
p.add_argument('--wait', type=float, default=10, help='seconds to wait for replies (longer for WILCO)')
p.add_argument('kind', choices=['text', 'mission', 'point', 'drop'])
p.add_argument('lines', nargs='*', help='text lines (kind text)')
p.add_argument('--lat', type=float, default=42.0833333)
p.add_argument('--lon', type=float, default=42.6666667)
p.add_argument('--elev-ft', type=float, default=0)
p.add_argument('--text', default='')
p.add_argument('--id', default='T1', help='point id')
p.add_argument('--label', default='')
p.add_argument('--format', default='J3.5', choices=['J3.5', 'J12.6'])
a = p.parse_args()

mid = 'FAKE-' + uuid.uuid4().hex[:8]
msg = {'type': 'dl_message', 'version': 1, 'id': mid, 'kind': a.kind, 'from': a.sender,
       'recipient': {'dcs_unit': a.unit}}
if a.kind == 'text':
    msg['lines'] = a.lines or ['TEST MESSAGE']
elif a.kind in ('mission', 'point'):
    msg.update(lat=a.lat, lon=a.lon, elev_ft=a.elev_ft)
    if a.kind == 'mission':
        msg['text'] = a.text
    else:
        msg.update(point_id=a.id, label=a.label, format=a.format)
elif a.kind == 'drop':
    msg['point_id'] = a.id

ghost, gport = a.gateway.rsplit(':', 1)
rx = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
rx.bind(('0.0.0.0', a.reply_port))
rx.settimeout(0.5)
socket.socket(socket.AF_INET, socket.SOCK_DGRAM).sendto(json.dumps(msg).encode(), (ghost, int(gport)))
print('sent', json.dumps(msg), flush=True)

status = None
end = time.time() + a.wait
while time.time() < end:
    try:
        d, src = rx.recvfrom(65535)
    except socket.timeout:
        continue
    try:
        m = json.loads(d)
    except ValueError:
        continue
    if m.get('id') != mid:
        continue
    print('reply:', json.dumps(m), flush=True)
    if m.get('type') == 'dl_status':
        status = m.get('status')
        if a.kind in ('text', 'point', 'drop'):
            break
print('RESULT', 'PASS' if status == 'delivered' else 'FAIL')
sys.exit(0 if status == 'delivered' else 1)
