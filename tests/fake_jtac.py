"""Fake ATAK JTAC: sends a TAK client's self-SA (CoT XML) to the SA multicast,
so the gateway turns it into a K05.01 ground PPLI on the jet's TAD.

  python tests\\fake_jtac.py --lat 41.80 --lon 44.25
  python tests\\fake_jtac.py --near-ownship 8000 --bearing 90
      waits for the gateway's own-jet CoT (uid DCS-...) on the multicast and
      puts the JTAC 8 km from the jet's first position, on bearing 90 (true)
  python tests\\fake_jtac.py --lat 41.80 --lon 44.25 --walk 1.5
      walks north-east at 1.5 m/s (course/speed in <track>)

Close WinTAK first if it holds port 6969. Ctrl+C to stop.
"""
import argparse
import math
import socket
import struct
import time
from datetime import datetime, timedelta, timezone

GROUP, PORT = '239.2.3.1', 6969


def iso(t):
    return t.strftime('%Y-%m-%dT%H:%M:%S.') + f'{t.microsecond // 1000:03d}Z'


def self_sa(uid, callsign, role, lat, lon, hae, course, speed, stale_s=60):
    now = datetime.now(timezone.utc)
    return (f'<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            f'<event version="2.0" uid="{uid}" type="a-f-G-U-C" how="m-g" time="{iso(now)}" start="{iso(now)}" '
            f'stale="{iso(now + timedelta(seconds=stale_s))}"><point lat="{lat:.7f}" lon="{lon:.7f}" hae="{hae:.1f}" '
            f'ce="5.0" le="5.0"/><detail><takv os="34" version="5.2.0" device="FAKE" platform="ATAK-CIV"/>'
            f'<contact endpoint="*:-1:stcp" callsign="{callsign}"/><uid Droid="{callsign}"/>'
            f'<__group role="{role}" name="Cyan"/><status battery="90"/>'
            f'<track course="{course:.1f}" speed="{speed:.2f}"/></detail></event>').encode()


def offset(lat, lon, dist_m, bearing_deg):
    r = 6371000.0
    b, la, lo = math.radians(bearing_deg), math.radians(lat), math.radians(lon)
    d = dist_m / r
    la2 = math.asin(math.sin(la) * math.cos(d) + math.cos(la) * math.sin(d) * math.cos(b))
    lo2 = lo + math.atan2(math.sin(b) * math.sin(d) * math.cos(la), math.cos(d) - math.sin(la) * math.sin(la2))
    return math.degrees(la2), math.degrees(lo2)


def wait_ownship(timeout):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(('', PORT))
    s.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, struct.pack('4s4s', socket.inet_aton(GROUP), socket.inet_aton('0.0.0.0')))
    s.settimeout(1.0)
    end = time.time() + timeout
    while time.time() < end:
        try:
            data, _ = s.recvfrom(65535)
        except socket.timeout:
            continue
        t = data.decode(errors='replace')
        if 'uid="DCS-' in t and '<point' in t:
            lat = float(t.split('lat="', 1)[1].split('"', 1)[0])
            lon = float(t.split('lon="', 1)[1].split('"', 1)[0])
            return lat, lon
    raise SystemExit('no own-jet CoT (uid DCS-...) seen on the multicast: is the jet in the air with the gateway running?')


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--lat', type=float)
    ap.add_argument('--lon', type=float)
    ap.add_argument('--hae', type=float, default=500.0)
    ap.add_argument('--near-ownship', type=float, metavar='METRES')
    ap.add_argument('--bearing', type=float, default=90.0)
    ap.add_argument('--callsign', default='JTAC1')
    ap.add_argument('--uid', default='ANDROID-fakejtac0001')
    ap.add_argument('--role', default='Forward Observer')
    ap.add_argument('--interval', type=float, default=3.0)
    ap.add_argument('--walk', type=float, default=0.0, help='speed in m/s, course 45')
    ap.add_argument('--count', type=int, default=0, help='stop after this many (0: forever)')
    ap.add_argument('--to', default=None, help='also send to host:port (unicast, e.g. cot_udp_input)')
    a = ap.parse_args()
    if a.near_ownship:
        jlat, jlon = wait_ownship(120)
        lat, lon = offset(jlat, jlon, a.near_ownship, a.bearing)
        print(f'jet at {jlat:.5f} {jlon:.5f}; JTAC {a.near_ownship:.0f} m on {a.bearing:.0f} -> {lat:.5f} {lon:.5f}')
    elif a.lat is not None and a.lon is not None:
        lat, lon = a.lat, a.lon
    else:
        raise SystemExit('give --lat/--lon or --near-ownship')
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
    s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 1)
    s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_LOOP, 1)
    uni = None
    if a.to:
        h, p = a.to.rsplit(':', 1)
        uni = (h, int(p))
    n = 0
    while True:
        msg = self_sa(a.uid, a.callsign, a.role, lat, lon, a.hae, 45.0 if a.walk else 0.0, a.walk)
        s.sendto(msg, (GROUP, PORT))
        if uni:
            s.sendto(msg, uni)
        n += 1
        print(f'{n}: {a.callsign} {lat:.6f} {lon:.6f}')
        if a.count and n >= a.count:
            break
        time.sleep(a.interval)
        if a.walk:
            lat, lon = offset(lat, lon, a.walk * a.interval, 45.0)


if __name__ == '__main__':
    main()
