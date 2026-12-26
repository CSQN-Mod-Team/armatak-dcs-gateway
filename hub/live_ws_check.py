"""Live check of the client DLL's WinHTTP WebSocket against a real hub, on
Windows after build.cmd:  python hub\\live_ws_check.py

Starts a hub on localhost (TLS, fresh self-signed cert), puts a fake player
'Hog 1-1' in the roster, runs out\\lua_host.exe tests\\test_ws_live.lua twice
(right pin, then a wrong pin) and sends one cas_request through the hub. The
DCS server's link runs beside the pilot's, on the DLL's second connection.
Prints PASS/FAIL per step; exit code 0 when all pass.
"""
import asyncio
import json
import os
import socket
import sys
import tempfile

sys.path.insert(0, os.path.dirname(__file__))
import sadl_hub as H  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HOST = os.path.join(ROOT, "out", "lua_host.exe" if os.name == "nt" else "lua_host")

TOKEN = "live-check-token-0123456789"


async def main():
    tmp = tempfile.mkdtemp()
    cert, key = os.path.join(tmp, "c.pem"), os.path.join(tmp, "k.pem")
    H.gen_cert(cert, key, "localhost")
    cfg = H.merge(H.DEFAULTS, {"hub": {"admin_token": TOKEN, "log_dir": tmp},
                               "clients": {"host": "127.0.0.1", "port": 0, "cert": cert, "key": key},
                               "server_hook": {"port": 0, "remote": True}, "jtac_udp": {"host": "127.0.0.1", "port": 0},
                               "cot_tcp": {"enabled": False}})
    ctx, pin = H.make_ssl(cfg)
    hub = H.Hub(cfg, pin)
    await hub.start(ctx)
    ports = hub.ports()
    hub.apply_roster([{"id": 2, "ucid": "u2", "name": "live", "side": 2, "slot": "101", "unit": "Hog 1-1"}], 0)
    code = hub.slots[2].code
    url = f"wss://127.0.0.1:{ports['clients']}/sadl"
    results = []

    async def run(mode, pin_arg):
        p = await asyncio.create_subprocess_exec(HOST, os.path.join(ROOT, "tests", "test_ws_live.lua"), ROOT,
                                                 url, pin_arg, code, mode, TOKEN, stdout=asyncio.subprocess.PIPE)
        lines = []
        while True:
            raw = await asyncio.wait_for(p.stdout.readline(), 40)
            if not raw:
                break
            line = raw.decode().rstrip()
            lines.append(line)
            print("   lua:", line)
            if line.startswith("LINKED"):
                tx = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                tx.sendto(json.dumps({"type": "cas_request", "id": "LIVE-1", "recipient": {"dcs_unit": "Hog 1-1"},
                                      "nineline": {"lat": "42.1", "lon": "42.5"}}).encode(),
                          ("127.0.0.1", ports["jtac_udp"]))
        await p.wait()
        return lines

    lines = await run("ok", pin)
    results.append(("TLS connect with pin, hello, welcome", any(l.startswith("LINKED") for l in lines)))
    results.append(("tasking delivered over the link", any(l == "DELIVER LIVE-1" for l in lines)))
    await asyncio.sleep(0.3)
    results.append(("WILCO reached the hub", not any(p.msg_id == "LIVE-1" for p in hub.pending.values())))
    results.append(("DCS server link beside the pilot's", "SERVER LINKED" in lines))
    results.append(("DCS server link outlives the pilot's", "SERVER STILL LINKED" in lines))
    lines = await run("badpin", pin)
    results.append(("wrong pin refused", any("does not match the pin" in l for l in lines)))
    await hub.stop()
    ok = True
    for name, r in results:
        print(("PASS " if r else "FAIL ") + name)
        ok = ok and r
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(asyncio.run(main()))
