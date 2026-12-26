"""Print gateway replies (cas_status / cas_response) arriving on a UDP port.
usage: python reply_listener.py [port] [seconds]"""
import socket, sys, time

port = int(sys.argv[1]) if len(sys.argv) > 1 else 17201
secs = float(sys.argv[2]) if len(sys.argv) > 2 else 300
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(('0.0.0.0', port))
s.settimeout(0.5)
end = time.time() + secs
print('listening on udp/%d' % port, flush=True)
while time.time() < end:
    try:
        d, src = s.recvfrom(65535)
    except socket.timeout:
        continue
    print('%s %s' % (time.strftime('%H:%M:%S'), d.decode('utf-8', 'replace')), flush=True)
