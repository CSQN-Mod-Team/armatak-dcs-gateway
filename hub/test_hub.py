"""Offline tests for sadl_hub.py: a real hub on localhost ports, with a fake
server hook (TCP), fake pilot clients (TLS WebSocket, pinned), a fake ArmaTAK
JTAC (UDP JSON) and a fake ATAK EUD (CoT TCP stream).

usage: python -m unittest hub/test_hub.py   (needs openssl on PATH for the test cert)
"""
import asyncio
import base64
import hashlib
import json
import logging
import os
import re
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(__file__))
import sadl_hub as H  # noqa: E402

TOKEN = "test-admin-token"


def free_udp_port():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


class WsClient:
    """Minimal masked WebSocket client, like the DLL's WinHTTP side."""

    def __init__(self, r, w):
        self.r, self.w = r, w

    @classmethod
    async def connect(cls, port, tls=True):
        ctx = None
        if tls:
            ctx = ssl.create_default_context()
            ctx.check_hostname = False
            ctx.verify_mode = ssl.CERT_NONE   # pinned instead, see pin()
        r, w = await asyncio.open_connection("127.0.0.1", port, ssl=ctx)
        key = base64.b64encode(os.urandom(16)).decode()
        w.write((f"GET /sadl HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                 f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode())
        resp = await r.readuntil(b"\r\n\r\n")
        assert b" 101 " in resp, resp
        return cls(r, w)

    def pin(self):
        der = self.w.get_extra_info("ssl_object").getpeercert(binary_form=True)
        return base64.urlsafe_b64encode(hashlib.sha256(der).digest()).rstrip(b"=").decode()

    def send(self, obj):
        self.w.write(H.ws_frame(0x1, json.dumps(obj).encode(), mask=True))

    async def recv(self, timeout=3):
        async def one():
            while True:
                h = await self.r.readexactly(2)
                op, n = h[0] & 0x0F, h[1] & 0x7F
                if n == 126:
                    n = int.from_bytes(await self.r.readexactly(2), "big")
                elif n == 127:
                    n = int.from_bytes(await self.r.readexactly(8), "big")
                data = await self.r.readexactly(n)
                if op == 0x8:
                    return None
                if op == 0x1:
                    return json.loads(data)
        return await asyncio.wait_for(one(), timeout)

    async def recv_type(self, typ, timeout=3):
        end = time.monotonic() + timeout
        while True:
            m = await self.recv(max(0.05, end - time.monotonic()))
            if m is None or m.get("type") == typ:
                return m


class UdpJtac(asyncio.DatagramProtocol):
    def __init__(self):
        self.q = asyncio.Queue()

    def datagram_received(self, data, addr):
        self.q.put_nowait(json.loads(data))

    async def get(self, timeout=3, **match):
        end = time.monotonic() + timeout
        while True:
            m = await asyncio.wait_for(self.q.get(), max(0.05, end - time.monotonic()))
            if all(m.get(k) == v for k, v in match.items()):
                return m


def cot_ppli(uid, cs, lat=42.1, lon=42.4, typ="a-f-G-U-C-I"):
    t = H.now_iso()
    return (f'<?xml version="1.0"?><event version="2.0" uid="{uid}" type="{typ}" how="m-g" time="{t}" '
            f'start="{t}" stale="{t}"><point lat="{lat}" lon="{lon}" hae="10" ce="9" le="9"/>'
            f'<detail><contact callsign="{cs}" endpoint="*:-1:stcp"/></detail></event>')


def cot_point(uid, name, lat, lon):
    t = H.now_iso()
    return (f'<event version="2.0" uid="{uid}" type="b-m-p-w" how="h-g-i-g-o" time="{t}" start="{t}" stale="{t}">'
            f'<point lat="{lat}" lon="{lon}" hae="0" ce="9" le="9"/><detail><contact callsign="{name}"/></detail></event>')


def cot_nineline(uid, dest_cs=None, dest_uid=None, ip_uid="IP-1"):
    t = H.now_iso()
    dest = ""
    if dest_cs or dest_uid:
        dest = f'<marti><dest {"callsign" if dest_cs else "uid"}="{dest_cs or dest_uid}"/></marti>'
    return (f'<event version="2.0" uid="{uid}" type="b-m-p-s-p-i" how="h-g-i-g-o" time="{t}" start="{t}" stale="{t}">'
            f'<point lat="42.2" lon="42.6" hae="50" ce="9" le="9"/><detail><contact callsign="TGT 1"/>'
            f'<nineline line_1="HAMMER" line_1_uid="{ip_uid}" line_2="090" line_3="5.0" '
            f'line_5_description="2 BTR" line_7="WP" line_9="HOME" cas_toc="2"/>{dest}</detail></event>')


class HubBase(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.tmp = tempfile.mkdtemp()
        cert, key = os.path.join(self.tmp, "c.pem"), os.path.join(self.tmp, "k.pem")
        H.gen_cert(cert, key, "test-hub")
        self.reply_port = free_udp_port()
        cfg = H.merge(H.DEFAULTS, {
            "hub": {"admin_token": TOKEN, "public_url": "wss://hub.example:17300/sadl", "log_dir": self.tmp,
                    "pair_resend_s": 3600},
            "clients": {"host": "127.0.0.1", "port": 0, "cert": cert, "key": key},
            "server_hook": {"port": 0},
            "jtac_udp": {"host": "127.0.0.1", "port": 0, "reply_port": self.reply_port},
            "cot_tcp": {"host": "127.0.0.1", "port": 0, **getattr(self, "extra_cot", {})},
        })
        ctx, pin = H.make_ssl(cfg)
        self.hub = H.Hub(cfg, pin)
        await self.hub.start(ctx)
        self.ports = self.hub.ports()
        loop = asyncio.get_running_loop()
        self.jtac_tx, _ = await loop.create_datagram_endpoint(asyncio.DatagramProtocol, family=socket.AF_INET)
        self.jtac_rx_t, self.jtac = await loop.create_datagram_endpoint(UdpJtac, local_addr=("127.0.0.1", self.reply_port))
        self.open = []

    async def asyncTearDown(self):
        for w in self.open:
            w.close()
        self.jtac_tx.close()
        self.jtac_rx_t.close()
        await self.hub.stop()
        if self.hub.events.f:
            self.hub.events.f.close()

    # ------------------------------------------------------------ helpers
    async def server_hook(self, token=TOKEN):
        r, w = await asyncio.open_connection("127.0.0.1", self.ports["server_hook"])
        self.open.append(w)
        w.write((json.dumps({"type": "hello", "token": token, "server": "test"}) + "\n").encode())
        return r, w

    async def read_json(self, r, typ, timeout=3):
        end = time.monotonic() + timeout
        while True:
            line = await asyncio.wait_for(r.readline(), max(0.05, end - time.monotonic()))
            if not line:
                return None
            m = json.loads(line)
            if m.get("type") == typ:
                return m

    def roster(self, w, players):
        w.write((json.dumps({"type": "roster", "players": players}) + "\n").encode())

    @staticmethod
    def player(pid, unit, side=2, callsign=None):
        return {"id": pid, "ucid": f"ucid{pid}", "name": f"pilot{pid}", "side": side, "slot": str(100 + pid),
                "unit": unit, "callsign": callsign or unit, "group": unit + " grp", "group_id": 7 + pid,
                "unit_type": "A-10C_2"}

    async def paired_client(self, r, w, pid, unit, **kw):
        self.roster(w, [self.player(pid, unit, **kw)])
        pair = await self.read_json(r, "pair")
        return await self.link(pair)

    async def link(self, pair):
        prefix, url, pin, code, unit = pair["line"].split("|")
        c = await WsClient.connect(self.ports["clients"])
        self.open.append(c.w)
        self.assertEqual(c.pin(), pin)
        c.send({"type": "hello", "version": 1, "code": code, "unit": unit, "mod": "test"})
        welcome = await c.recv()
        self.assertEqual(welcome["type"], "welcome", welcome)
        return c

    def jtac_send(self, obj):
        self.jtac_tx.sendto(json.dumps(obj).encode(), ("127.0.0.1", self.ports["jtac_udp"]))

    @staticmethod
    def cas(rid, unit):
        return {"type": "cas_request", "version": 1, "id": rid, "recipient": {"dcs_unit": unit},
                "nineline": {"lat": "42.1666667", "lon": "42.5", "hae": "120", "ip_name": "Hammer",
                             "heading": "090", "distance": "9260", "description": "2 BTR", "sender": "FAKE"}}


class HubTest(HubBase):
    async def test_fallback_distance_uses_distance_m(self):
        # ArmaTAK sends ATAK's own figure in `distance` and metres in `distance_m`
        _, _, lines = H.fallback_content({"type": "cas_request", "nineline": {"distance": "5.0", "distance_m": "9260.0"}})
        self.assertTrue(any("5.0 NM" in line for line in lines), lines)
        _, _, lines = H.fallback_content({"type": "cas_request", "nineline": {"distance_m": "5000.0", "munition_category": "Rotary"}})
        self.assertTrue(any("5.0 KM" in line for line in lines), lines)

    async def test_server_hook_needs_token(self):
        r, w = await self.server_hook("wrong")
        self.assertEqual(await asyncio.wait_for(r.read(), 3), b"")
        r, w = await self.server_hook()
        self.assertEqual((await self.read_json(r, "welcome"))["type"], "welcome")

    async def test_pair_line_and_bad_code(self):
        r, w = await self.server_hook()
        self.roster(w, [self.player(2, "Hog 1-1"), {"id": 3, "name": "spectator", "slot": "", "unit": ""}])
        pair = await self.read_json(r, "pair")
        self.assertEqual(pair["player_id"], 2)
        parts = pair["line"].split("|")
        self.assertEqual(parts[0] + "|", H.PAIR_PREFIX)
        self.assertEqual(parts[1], "wss://hub.example:17300/sadl")
        self.assertEqual(parts[2], self.hub.pin)
        self.assertEqual(parts[4], "Hog 1-1")
        c = await WsClient.connect(self.ports["clients"])
        self.open.append(c.w)
        c.send({"type": "hello", "code": "nope"})
        self.assertEqual((await c.recv())["type"], "error")

    async def test_udp_tasking_round_trip(self):
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 2, "Hog 1-1")
        self.jtac_send(self.cas("REQ-1", "Hog 1-1"))
        d = await c.recv_type("deliver")
        self.assertEqual(d["msg"]["id"], "REQ-1")
        self.assertEqual(d["msg"]["recipient"]["dcs_unit"], "Hog 1-1")
        c.send({"type": "cas_status", "ref": d["ref"], "id": "whatever", "dcs_unit": "spoof", "status": "delivered"})
        st = await self.jtac.get(type="cas_status")
        self.assertEqual((st["id"], st["dcs_unit"], st["status"]), ("REQ-1", "Hog 1-1", "delivered"))
        c.send({"type": "cas_response", "ref": d["ref"], "response": "WILCO", "seconds": 6.5})
        resp = await self.jtac.get(type="cas_response")
        self.assertEqual((resp["id"], resp["response"]), ("REQ-1", "WILCO"))
        self.assertNotIn(d["ref"], self.hub.pending)

    async def test_reply_to_source_answers_the_sending_port(self):
        # A JTAC behind a home router: only the port the 9-line came from is open.
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 2, "Hog 1-1")
        tx, jtac = await asyncio.get_running_loop().create_datagram_endpoint(UdpJtac, local_addr=("127.0.0.1", 0))
        self.addCleanup(tx.close)
        hub = ("127.0.0.1", self.ports["jtac_udp"])

        def send(obj):
            tx.sendto(json.dumps(dict(obj, reply_to="source")).encode(), hub)

        send(self.cas("REQ-S1", "Hog 1-1"))
        d = await c.recv_type("deliver")
        rejected = self.hub.stats["rejected_inputs"]
        tx.sendto(b'{"type":"keepalive","version":1}', hub)      # holds the router's mapping open
        c.send({"type": "cas_status", "ref": d["ref"], "status": "delivered"})
        c.send({"type": "cas_response", "ref": d["ref"], "response": "WILCO", "seconds": 6.5})
        self.assertEqual((await jtac.get(type="cas_response"))["id"], "REQ-S1")
        c.send({"type": "spi", "lat": 42.0, "lon": 42.0})
        await jtac.get(type="spi")
        bad = self.cas("REQ-S2", "Hog 1-1")
        bad["nineline"]["lat"] = "123"
        send(bad)
        self.assertEqual((await jtac.get(type="cas_status", id="REQ-S2"))["status"], "rejected")
        self.assertEqual(self.hub.stats["rejected_inputs"], rejected)
        self.assertTrue(self.jtac.q.empty())                     # nothing went to reply_port

    async def test_sender_clock_skew(self):
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 2, "Hog 1-1")

        def cas(mid, offset):
            return {"type": "cas_request", "version": 1, "id": mid, "recipient": {"dcs_unit": "Hog 1-1"},
                    "received_ms": int((time.time() + offset) * 1000), "nineline": {"lat": 42.1, "lon": 42.5}}

        for mid, offset in (("slow", -300), ("fast", 300)):
            self.jtac_send(cas(mid, offset))
            d = await c.recv_type("deliver")
            self.assertEqual(d["msg"]["id"], mid)
            self.assertAlmostEqual(d["hub_ms"] / 1000, time.time(), delta=5)
        self.jtac_send(cas("ancient", -7200))
        st = await self.jtac.get(id="ancient")
        self.assertEqual(st["status"], "rejected")
        self.assertIn("behind the hub", st["reason"])
        self.assertEqual(self.hub.skew_seen, {"127.0.0.1"})
        c.send({"type": "ping", "t": 1})
        pong = await c.recv_type("pong")
        self.assertAlmostEqual(pong["time_ms"] / 1000, time.time(), delta=5)

    async def test_same_nineline_from_two_senders(self):
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 2, "Hog 1-1")
        loop = asyncio.get_running_loop()
        tx2, other = await loop.create_datagram_endpoint(UdpJtac, local_addr=("127.0.0.1", 0))
        msg = {"type": "cas_request", "version": 1, "id": "DUP", "recipient": {"dcs_unit": "Hog 1-1"},
               "reply_to": "source", "nineline": {"lat": 42.1, "lon": 42.5, "description": "BTR"}}
        try:
            def send2(m):
                tx2.sendto(json.dumps(m).encode(), ("127.0.0.1", self.ports["jtac_udp"]))

            self.jtac_send(dict(msg, reply_to=None))
            d = await c.recv_type("deliver")
            send2(dict(msg, received_ms=int(time.time() * 1000), via="dest"))
            await asyncio.sleep(0.2)
            c.send({"type": "cas_status", "ref": d["ref"], "status": "delivered"})
            c.send({"type": "cas_response", "ref": d["ref"], "response": "WILCO"})
            for j in (self.jtac, other):
                self.assertEqual((await j.get(type="cas_status"))["status"], "delivered")
                self.assertEqual((await j.get(type="cas_response"))["response"], "WILCO")
            send2(msg)                                # late repeat: the answer again, no delivery
            edited = dict(msg, nineline=dict(msg["nineline"], description="T72"))
            send2(edited)
            d2 = await c.recv_type("deliver")
            self.assertEqual(d2["msg"]["nineline"]["description"], "T72")
            self.assertEqual(self.hub.stats["tasked"], 4)
        finally:
            tx2.close()

    async def test_callsign_addressing_and_coalition(self):
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 2, "Unit #001", callsign="Hog 1-1")
        self.jtac_send(self.cas("REQ-2", "HOG11"))
        self.assertEqual((await c.recv_type("deliver"))["msg"]["id"], "REQ-2")
        # Red jet, blue JTAC input: never delivered.
        self.roster(w, [self.player(2, "Unit #001", callsign="Hog 1-1"), self.player(4, "Red 1", side=1)])
        await self.read_json(r, "pair")
        self.jtac_send(self.cas("REQ-3", "Red 1"))
        st = await self.jtac.get(type="cas_status", id="REQ-3")
        self.assertEqual(st["status"], "unassigned")

    async def test_unassigned_and_validation(self):
        self.jtac_send(self.cas("REQ-4", "Nobody 1"))
        st = await self.jtac.get(type="cas_status", id="REQ-4")
        self.assertEqual(st["status"], "unassigned")
        self.assertEqual(len(self.hub.unassigned), 1)
        bad = self.cas("REQ-5", "Hog 1-1")
        bad["nineline"]["lat"] = "123"
        self.jtac_send(bad)
        st = await self.jtac.get(type="cas_status", id="REQ-5")
        self.assertEqual(st["status"], "rejected")

    async def test_client_cannot_answer_other_jets(self):
        r, w = await self.server_hook()
        self.roster(w, [self.player(2, "Hog 1-1"), self.player(3, "Hog 1-2")])
        p1 = await self.read_json(r, "pair")
        p2 = await self.read_json(r, "pair")
        c1, c2 = await self.link(p1), await self.link(p2)
        self.jtac_send(self.cas("REQ-6", "Hog 1-1"))
        d = await c1.recv_type("deliver")
        c2.send({"type": "cas_response", "ref": d["ref"], "response": "CANTCO"})
        c2.send({"type": "cot_out", "xml": cot_ppli("DCS-Hog_1-1", "fake")})
        await asyncio.sleep(0.3)
        self.assertTrue(self.jtac.q.empty())
        self.assertIn(d["ref"], self.hub.pending)

    async def test_fallback_without_mod(self):
        r, w = await self.server_hook()
        self.roster(w, [self.player(2, "Hog 1-1")])
        await self.read_json(r, "pair")
        self.jtac_send(self.cas("REQ-7", "Hog 1-1"))
        fb = await self.read_json(r, "fallback")
        self.assertEqual((fb["unit"], fb["group_id"]), ("Hog 1-1", 9))
        self.assertAlmostEqual(fb["lat"], 42.1666667)
        self.assertTrue(any("2 BTR" in l for l in fb["lines"]))
        st = await self.jtac.get(type="cas_status", id="REQ-7")
        self.assertEqual(st["status"], "fallback")

    async def test_slot_change_cancels_and_kicks(self):
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 2, "Hog 1-1")
        self.jtac_send(self.cas("REQ-8", "Hog 1-1"))
        await c.recv_type("deliver")
        self.roster(w, [self.player(2, "Hog 1-2")])
        bye = await c.recv_type("bye")
        self.assertEqual(bye["reason"], "pilot changed slot")
        st = await self.jtac.get(type="cas_status", id="REQ-8")
        self.assertEqual(st["status"], "cancelled")
        pair = await self.read_json(r, "pair")
        self.assertEqual(pair["unit"], "Hog 1-2")

    async def eud(self):
        er, ew = await asyncio.open_connection("127.0.0.1", self.ports["cot_tcp"])
        self.open.append(ew)
        ew.write(cot_ppli("ANDROID-jtac1", "WARRIOR 21").encode())
        await asyncio.sleep(0.2)
        return er

    async def next_event(self, er, timeout=3):
        return (await asyncio.wait_for(er.readuntil(b"</event>"), timeout)).decode()

    async def test_jet_times_come_from_the_hub_clock(self):
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 2, "Hog 1-1")
        er = await self.eud()
        xml = cot_ppli("DCS-Hog_1-1", "HOG 11", typ="a-f-A-M-F-A")
        for hours, stale_s, want_s in ((-3, 25, 25), (3, 25, 25), (0, -5, 10), (0, 86400, 10)):
            t = time.time() + hours * 3600                # the pilot's clock
            stamps = {"time": H.now_iso(t), "start": H.now_iso(t), "stale": H.now_iso(t + stale_s)}
            for k, v in stamps.items():
                xml = re.sub(rf' {k}="[^"]*"', f' {k}="{v}"', xml, count=1)
            before = time.time()
            c.send({"type": "cot_out", "xml": xml})
            ev = H.cot_parse(await self.next_event(er))["root"]
            sent = H.parse_iso(ev.get("time"))
            self.assertTrue(before - 0.01 <= sent <= time.time() + 0.01, ev.attrib)
            self.assertEqual(ev.get("start"), ev.get("time"))
            self.assertAlmostEqual(H.parse_iso(ev.get("stale")) - sent, want_s, delta=0.01)

    async def test_delete_when_the_pilot_changes_slot_or_leaves(self):
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 2, "Hog 1-1")
        er = await self.eud()
        c.send({"type": "cot_out", "xml": cot_ppli("DCS-Hog_1-1", "HOG 11", typ="a-f-A-M-F-F")})
        c.send({"type": "cot_out", "xml": cot_ppli("DCS-Hog_1-1.SPI", "HOG 11 SPI", typ="b-m-p-s-p-i")})
        await self.next_event(er)
        await self.next_event(er)
        self.roster(w, [self.player(2, "Hog 1-2")])
        for uid, typ in (("DCS-Hog_1-1.SPI", "b-m-p-s-p-i"), ("DCS-Hog_1-1", "a-f-A-M-F-F")):
            ev = H.cot_parse(await self.next_event(er))
            self.assertEqual((ev["type"], ev["uid"]), ("t-x-d-d", uid + ".delete"))
            link = ev["root"].find("detail/link")
            self.assertEqual((link.get("uid"), link.get("type")), (uid, typ))
        c = await self.link(await self.read_json(r, "pair"))
        c.send({"type": "cot_out", "xml": cot_ppli("DCS-Hog_1-2", "HOG 12", typ="a-f-A-M-F-A")})
        await self.next_event(er)
        self.roster(w, [])                                    # back to spectators, or gone
        self.assertIn('uid="DCS-Hog_1-2.delete"', await self.next_event(er))

    async def test_no_delete_for_a_jet_that_never_reported(self):
        r, w = await self.server_hook()
        await self.paired_client(r, w, 2, "Hog 1-1")
        er = await self.eud()
        self.roster(w, [])
        with self.assertRaises(asyncio.TimeoutError):
            await self.next_event(er, 0.5)

    async def test_a_lost_link_is_no_delete(self):
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 2, "Hog 1-1")
        er = await self.eud()
        c.send({"type": "cot_out", "xml": cot_ppli("DCS-Hog_1-1", "HOG 11", typ="a-f-A-M-F-A")})
        await self.next_event(er)
        c.w.close()                                           # still in the cockpit
        with self.assertRaises(asyncio.TimeoutError):
            await self.next_event(er, 0.5)

    async def test_chat_from_a_jet_names_its_type(self):
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 2, "Apache 1-1")
        er, ew = await asyncio.open_connection("127.0.0.1", self.ports["cot_tcp"])
        self.open.append(ew)
        ew.write(cot_ppli("ANDROID-jtac1", "WARRIOR 21").encode())
        await asyncio.sleep(0.2)
        c.send({"type": "cot_out", "xml": cot_ppli("DCS-Apache_1-1", "APACHE 11", typ="a-f-A-M-H-A")})
        await self.next_event(er)
        ew.write(cot_nineline("NL-T", dest_cs="APACHE 11").encode())
        d = await c.recv_type("cot")
        c.send({"type": "cas_response", "ref": d["ref"], "response": "WILCO", "seconds": 4})
        self.assertIn('<link uid="DCS-Apache_1-1" type="a-f-A-M-H-A" relation="p-p"/>', await self.next_event(er))

    async def test_cot_eud_nineline_geochat(self):
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 2, "Hog 1-1")
        c.send({"type": "cot_out", "xml": cot_ppli("DCS-Hog_1-1", "HOG 11", typ="a-f-A-M-F-A").replace(' endpoint="*:-1:stcp"', '')})
        er, ew = await asyncio.open_connection("127.0.0.1", self.ports["cot_tcp"])
        self.open.append(ew)
        ew.write(cot_ppli("ANDROID-jtac1", "WARRIOR 21").encode())
        ew.write(cot_point("IP-1", "HAMMER", 42.0, 42.3).encode())
        await asyncio.sleep(0.2)
        # The jet's next PPLI reaches the EUD, routable through the hub.
        c.send({"type": "cot_out", "xml": cot_ppli("DCS-Hog_1-1", "HOG 11", typ="a-f-A-M-F-A").replace(' endpoint="*:-1:stcp"', '')})
        got = (await asyncio.wait_for(er.readuntil(b"</event>"), 3)).decode()
        self.assertIn('uid="DCS-Hog_1-1"', got)
        self.assertIn('endpoint="*:-1:stcp"', got)
        ew.write(cot_nineline("NL-1", dest_cs="HOG 11").encode())
        d = await c.recv_type("cot")
        self.assertIn("<nineline", d["xml"])
        self.assertEqual(len(d["context"]), 1)
        self.assertIn('uid="IP-1"', d["context"][0])
        c.send({"type": "cas_response", "ref": d["ref"], "response": "WILCO", "seconds": 4})
        chat = (await asyncio.wait_for(er.readuntil(b"</event>"), 3)).decode()
        self.assertIn('type="b-t-f"', chat)
        self.assertIn("Hog 1-1: WILCO, 9-line NL-1", chat)
        self.assertIn('uid1="ANDROID-jtac1"', chat)
        # Ping.
        t = H.now_iso()
        ew.write(f'<event version="2.0" uid="ping-1" type="t-x-c-t" how="h-g-i-g-o" time="{t}" start="{t}" stale="{t}"><point lat="0" lon="0" hae="0" ce="0" le="0"/><detail/></event>'.encode())
        pong = (await asyncio.wait_for(er.readuntil(b"</event>"), 3)).decode()
        self.assertIn('t-x-c-t-r', pong)

    async def test_cot_unaddressed_goes_to_queue(self):
        er, ew = await asyncio.open_connection("127.0.0.1", self.ports["cot_tcp"])
        self.open.append(ew)
        ew.write(cot_ppli("ANDROID-jtac1", "WARRIOR 21").encode())
        ew.write(cot_nineline("NL-2").encode())
        chat = (await asyncio.wait_for(er.readuntil(b"</event>"), 3)).decode()
        self.assertIn("UNASSIGNED", chat)
        self.assertEqual(len(self.hub.unassigned), 1)

    async def test_spi_to_subscribed_jtac(self):
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 2, "Hog 1-1")
        self.jtac_send({"type": "dl_message", "version": 1, "id": "S1", "kind": "subscribe", "from": "WARRIOR",
                        "recipient": {"dcs_unit": "Hog 1-1"}})
        await asyncio.sleep(0.2)
        c.send({"type": "spi", "dcs_unit": "x", "lat": 42.2, "lon": 42.6, "alt_m": 10, "source": "TGP"})
        spi = await self.jtac.get(type="spi")
        self.assertEqual(spi["dcs_unit"], "Hog 1-1")

    async def next_roster(self, pred, timeout=3):
        """The first roster whose jets satisfy `pred` (periodic ones repeat)."""
        end = time.monotonic() + timeout
        while True:
            m = await self.jtac.get(timeout=max(0.05, end - time.monotonic()), type="roster")
            if pred(m["jets"]):
                return m

    def subscribe_roster(self):
        self.jtac_send({"type": "dl_message", "version": 1, "kind": "subscribe", "roster": True})

    async def test_roster_on_subscribe_and_slot_change(self):
        r, w = await self.server_hook()
        self.roster(w, [self.player(2, "Hog 1-1", callsign="HOG11")])
        await self.read_json(r, "pair")
        self.subscribe_roster()
        m = await self.next_roster(lambda j: j)
        self.assertEqual((m["version"], m["part"], m["parts"]), (1, 1, 1))
        self.assertEqual(m["jets"], [{"dcs_unit": "Hog 1-1", "cot_uid": "DCS-Hog_1-1", "callsign": "HOG11",
                                      "side": "blue", "unit_type": "A-10C_2", "linked": False}])
        # the pilot moves to another jet: the old one is gone from the next list
        self.roster(w, [self.player(2, "Hog 1-2")])
        m = await self.next_roster(lambda j: [x["dcs_unit"] for x in j] == ["Hog 1-2"], timeout=1.5)
        self.roster(w, [])
        await self.next_roster(lambda j: j == [], timeout=1.5)

    async def test_roster_position_from_ppli_and_unlink(self):
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 2, "Hog 1-1")
        self.subscribe_roster()
        xml = cot_ppli("DCS-Hog_1-1", "HOG11", lat=42.5, lon=41.5, typ="a-f-A-M-F-A").replace(
            "</detail>", '<track course="270.0" speed="150.0"/>'
                         '<__video uid="v" url="rtsp://media.example:8554/abc"/></detail>')
        c.send({"type": "cot_out", "xml": xml, "alt_m": 3000.0})
        jet = (await self.next_roster(lambda j: j and "lat" in j[0], timeout=5))["jets"][0]
        self.assertEqual((jet["lat"], jet["lon"], jet["alt_m"], jet["heading_deg"], jet["speed_mps"]),
                         (42.5, 41.5, 3000.0, 270.0, 150.0))
        self.assertEqual((jet["callsign"], jet["linked"], jet["video_url"]),
                         ("HOG11", True, "rtsp://media.example:8554/abc"))
        self.assertEqual(jet["coord_frame"], "wgs84")
        # an old position is left out
        self.assertNotIn("lat", self.hub.roster_jets(2, time.monotonic() + H.ROSTER_POS_MAX_AGE_S + 1)[0])
        c.w.close()
        jet = (await self.next_roster(lambda j: j and not j[0]["linked"], timeout=1.5))["jets"][0]
        self.assertNotIn("lat", jet)
        self.assertNotIn("video_url", jet)

    async def test_roster_coalition_filter(self):
        r, w = await self.server_hook()
        self.roster(w, [self.player(2, "Hog 1-1", side=2), self.player(3, "Red 1-1", side=1)])
        await self.read_json(r, "pair")
        self.subscribe_roster()
        m = await self.next_roster(lambda j: j)
        self.assertEqual([x["dcs_unit"] for x in m["jets"]], ["Hog 1-1"])
        self.hub.cfg["jtac_udp"]["coalition"] = "any"
        m = await self.next_roster(lambda j: len(j) == 2, timeout=5)
        self.assertEqual({x["side"] for x in m["jets"]}, {"blue", "red"})

    async def test_roster_only_to_those_who_ask(self):
        r, w = await self.server_hook()
        self.roster(w, [self.player(2, "Hog 1-1")])
        await self.read_json(r, "pair")
        self.jtac_send({"type": "keepalive"})
        self.jtac_send({"type": "dl_message", "version": 1, "kind": "subscribe"})
        await asyncio.sleep(0.2)
        self.assertEqual(self.hub.roster_subs, {})
        # the keepalive form, answered on the sending port, also subscribes SPI
        loop = asyncio.get_running_loop()
        t, me = await loop.create_datagram_endpoint(UdpJtac, local_addr=("127.0.0.1", 0))
        self.addCleanup(t.close)
        t.sendto(json.dumps({"type": "keepalive", "roster": True, "reply_to": "source"}).encode(),
                 ("127.0.0.1", self.ports["jtac_udp"]))
        self.assertEqual((await me.get(type="roster"))["jets"][0]["dcs_unit"], "Hog 1-1")
        self.assertIn(("127.0.0.1", t.get_extra_info("sockname")[1]), self.hub.udp_subs)
        # and it lapses when not renewed
        self.assertEqual(self.hub.roster_live_subs(time.monotonic() + 1000), [])

    async def test_big_roster_is_split(self):
        r, w = await self.server_hook()
        self.roster(w, [self.player(i, f"Hog {i}") for i in range(2, 34)])
        await self.read_json(r, "pair")
        self.subscribe_roster()
        first = await self.jtac.get(type="roster")
        parts = [first]
        while len(parts) < first["parts"]:
            parts.append(await self.jtac.get(type="roster", seq=first["seq"]))
        self.assertGreater(first["parts"], 1)
        self.assertEqual(len({x["dcs_unit"] for p in parts for x in p["jets"]}), 32)
        for p in parts:
            self.assertLess(len(json.dumps(p, separators=(",", ":"))), 1250)

    async def test_status_page(self):
        r, w = await self.server_hook()
        await self.paired_client(r, w, 2, "Hog 1-1")
        ctx = ssl.create_default_context()
        ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE
        sr, sw = await asyncio.open_connection("127.0.0.1", self.ports["clients"], ssl=ctx)
        sw.write(f"GET /status HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer {TOKEN}\r\n\r\n".encode())
        body = (await asyncio.wait_for(sr.read(), 3)).split(b"\r\n\r\n", 1)[1]
        st = json.loads(body)
        self.assertEqual(st["jets"][0]["unit"], "Hog 1-1")
        self.assertTrue(st["jets"][0]["linked"])
        self.assertNotIn("ucid", json.dumps(st))
        # N3: the token in the URL is refused by default
        sr, sw = await asyncio.open_connection("127.0.0.1", self.ports["clients"], ssl=ctx)
        sw.write(f"GET /status?token={TOKEN} HTTP/1.1\r\nHost: x\r\n\r\n".encode())
        head = await asyncio.wait_for(sr.read(), 3)
        self.assertIn(b"404", head.split(b"\r\n", 1)[0])

    async def test_cot_connection_cap(self):
        self.hub.cfg["cot_tcp"]["max_conns_per_addr"] = 2
        conns = []
        for _ in range(2):
            r, w = await asyncio.open_connection("127.0.0.1", self.ports["cot_tcp"])
            conns.append((r, w)); self.open.append(w)
        await asyncio.sleep(0.2)
        r3, w3 = await asyncio.open_connection("127.0.0.1", self.ports["cot_tcp"])
        self.open.append(w3)
        self.assertEqual(await asyncio.wait_for(r3.read(), 3), b"")   # closed by the hub
        self.assertEqual(len(self.hub.cot_conns), 2)

    async def test_client_port_connection_cap(self):
        self.hub.cfg["clients"]["max_conns_per_addr"] = 2
        ctx = ssl.create_default_context(); ctx.check_hostname = False; ctx.verify_mode = ssl.CERT_NONE
        for _ in range(2):
            _, w = await asyncio.open_connection("127.0.0.1", self.ports["clients"], ssl=ctx)
            self.open.append(w)
        await asyncio.sleep(0.2)
        r3, w3 = await asyncio.open_connection("127.0.0.1", self.ports["clients"], ssl=ctx)
        self.open.append(w3)
        self.assertEqual(await asyncio.wait_for(r3.read(), 3), b"")   # closed by the hub
        for w in self.open:
            w.close()
        await asyncio.sleep(0.3)
        self.assertEqual(self.hub.client_conns, {})                    # counts go back down

    async def test_junk_does_not_break_the_inputs(self):
        hr, hw = await self.server_hook()
        await self.read_json(hr, "welcome")
        # roster entries that are not objects, and a side that is not a number
        self.roster(hw, ["x", 7, {"id": 1, "unit": "Hog 1", "side": "blue"},
                         {"id": 2, "ucid": "u2", "name": "P2", "side": 2, "slot": "2", "unit": "Hog 2"}])
        self.assertEqual((await self.read_json(hr, "pair"))["unit"], "Hog 2")
        # a client hello that is JSON but not an object
        c = await WsClient.connect(self.ports["clients"])
        self.open.append(c.w)
        c.w.write(H.ws_frame(0x1, b"[1,2]", mask=True))
        self.assertEqual((await c.recv_type("error"))["type"], "error")
        # CoT with junk coordinates, a DTD, then a real event on the same stream
        r, w = await asyncio.open_connection("127.0.0.1", self.ports["cot_tcp"])
        self.open.append(w)
        w.write(cot_ppli("EUD-1", "JTAC 1", lat="abc").encode())
        w.write(('<!DOCTYPE x [<!ENTITY a "b">]>' + cot_ppli("EUD-1", "JTAC 1")).encode())
        w.write(cot_ppli("EUD-1", "JTAC 1", lat="nan").encode())
        w.write(cot_ppli("EUD-1", "JTAC 1").encode())
        await asyncio.sleep(0.3)
        self.assertEqual([x.callsign for x in self.hub.cot_conns], ["JTAC 1"])   # still connected
        # deeply nested JSON on the UDP input is counted and dropped
        before = self.hub.stats["rejected_inputs"]
        self.jtac_tx.sendto(b"[" * 5000, ("127.0.0.1", self.ports["jtac_udp"]))
        self.jtac_tx.sendto(('{"type":"cas_request","a":' + "[" * 40 + "]" * 40 + "}").encode(),
                            ("127.0.0.1", self.ports["jtac_udp"]))
        await asyncio.sleep(0.2)
        self.assertEqual(self.hub.stats["rejected_inputs"], before + 2)

    async def test_refused_address_is_logged_once(self):
        allow = self.hub.cfg["jtac_udp"]["allow"]
        self.hub.cfg["jtac_udp"]["allow"] = H.LAN_ALLOW
        before = self.hub.stats["rejected_inputs"]
        try:
            with self.assertLogs("sadl-hub", "WARNING") as logs:
                for i in range(20):
                    self.hub.on_udp(b"{}", ("203.0.113.%d" % i, 5000))
        finally:
            self.hub.cfg["jtac_udp"]["allow"] = allow
        self.assertEqual(self.hub.stats["rejected_inputs"], before + 20)     # all counted
        self.assertEqual(len(logs.output), 1)                                # one line, not twenty
        self.assertIn("203.0.113.0", logs.output[0])
        self.assertIn("[jtac_udp]", logs.output[0])
        self.assertIn("replaces the default", logs.output[0])
        # a minute later: the next one is named, as `allow` needs it, with the count of the rest
        self.hub.refused_at["jtac_udp"] = (H.time.monotonic() - 61, 19)
        with self.assertLogs("sadl-hub", "WARNING") as logs:
            self.hub.refuse_address("jtac_udp", "::ffff:198.51.100.4")
        self.assertIn("refused 198.51.100.4, not in allow (19 more", logs.output[0])

    async def test_refused_eud_is_logged(self):
        allow = self.hub.cfg["cot_tcp"]["allow"]
        self.hub.cfg["cot_tcp"]["allow"] = ["203.0.113.7/32"]
        try:
            with self.assertLogs("sadl-hub", "WARNING") as logs:
                r, w = await asyncio.open_connection("127.0.0.1", self.ports["cot_tcp"])
                self.open.append(w)
                self.assertEqual(await asyncio.wait_for(r.read(), 5), b"")   # closed
        finally:
            self.hub.cfg["cot_tcp"]["allow"] = allow
        self.assertIn("cot_tcp: refused 127.0.0.1", logs.output[0])

    async def test_idle_eud_is_closed(self):
        self.hub.cfg["cot_tcp"]["idle_timeout_s"] = 0.3
        r, w = await asyncio.open_connection("127.0.0.1", self.ports["cot_tcp"])
        self.open.append(w)
        self.assertEqual(await asyncio.wait_for(r.read(), 3), b"")
        self.assertEqual(self.hub.cot_conns, [])

    async def test_stalled_eud_is_dropped(self):
        r, w = await asyncio.open_connection("127.0.0.1", self.ports["cot_tcp"])
        self.open.append(w)
        await asyncio.sleep(0.2)
        conn = self.hub.cot_conns[0]
        old = H.MAX_WRITE_BUFFER
        H.MAX_WRITE_BUFFER = 64 * 1024
        try:
            for _ in range(400):                  # the test never reads; the hub must not queue it all
                conn.send("x" * 65536)
            self.assertLess(conn.w.transport.get_write_buffer_size(), 64 * 1024 + 65536 + 1)
            await asyncio.sleep(0.2)
            self.assertEqual(self.hub.cot_conns, [])
        finally:
            H.MAX_WRITE_BUFFER = old

    async def test_pending_is_capped(self):
        hr, hw = await self.server_hook()
        await self.read_json(hr, "welcome")
        await self.paired_client(hr, hw, 1, "Hog 1")
        old = H.MAX_PENDING
        H.MAX_PENDING = 0
        try:
            self.jtac_tx.sendto(json.dumps({"type": "cas_request", "id": "full", "recipient": {"dcs_unit": "Hog 1"},
                                            "nineline": {"lat": 42.2, "lon": 42.6}}).encode(),
                                ("127.0.0.1", self.ports["jtac_udp"]))
            m = await self.jtac.get(id="full")
            self.assertEqual((m["status"], m["reason"]), ("rejected", "hub is busy"))
            self.assertEqual(self.hub.pending, {})
        finally:
            H.MAX_PENDING = old


class RemoteServerHookTest(HubBase):
    """The DCS server on another machine: its hook logs in on the pilots' TLS port."""

    async def dial(self, token=TOKEN, remote=True):
        self.hub.cfg["server_hook"]["remote"] = remote
        c = await WsClient.connect(self.ports["clients"])
        self.open.append(c.w)
        c.send({"type": "hello", "version": 1, "role": "server", "code": token, "server": "far"})
        return c, await c.recv()

    async def test_roster_pairing_and_fallback(self):
        c, m = await self.dial()
        self.assertEqual(m["type"], "welcome", m)
        c.send({"type": "ping", "t": 7})
        self.assertEqual((await c.recv_type("pong"))["t"], 7)
        c.send({"type": "roster", "players": [self.player(2, "Hog 1-1"), self.player(3, "Hog 1-2")]})
        pair = await c.recv_type("pair")
        self.assertEqual((pair["player_id"], pair["unit"]), (2, "Hog 1-1"))
        jet = await self.link(pair)                      # the pilot links with the code from the far server
        self.jtac_send(self.cas("REQ-R1", "Hog 1-1"))
        self.assertEqual((await jet.recv_type("deliver"))["msg"]["id"], "REQ-R1")
        self.jtac_send(self.cas("REQ-R2", "Hog 1-2"))    # no mod: F10 through the far server
        self.assertEqual((await c.recv_type("fallback"))["unit"], "Hog 1-2")
        self.assertTrue(self.hub.status()["server_hook"])
        c.w.close()
        for _ in range(100):
            if not self.hub.status()["server_hook"]:
                break
            await asyncio.sleep(0.02)
        self.assertFalse(self.hub.status()["server_hook"])
        self.assertEqual(set(self.hub.slots), {2, 3})    # a dropped link empties no cockpit

    async def test_pairing_line_is_sent_less_often_to_a_slot_that_never_links(self):
        # A pilot without the mod sees every pairing line in chat. The line is
        # re-sent after pair_resend_s, then at twice the wait each time, up to
        # every ten minutes (it used to be every pair_resend_s for the whole mission).
        self.hub.cfg["hub"]["pair_resend_s"] = 30
        c, _ = await self.dial()
        c.send({"type": "roster", "players": [self.player(2, "Hog 1-1")]})
        await c.recv_type("pair")                        # the first line, when the pilot takes the slot
        s = self.hub.slots[2]
        t0, mono = s.last_pair, time.monotonic()
        gaps, last = [], t0
        for dt in range(1, 3601):                        # one hour, a tick a second
            self.hub.tick(t0 + dt, mono)
            if s.last_pair != last:
                gaps.append(round(s.last_pair - last))
                last = s.last_pair
        self.assertEqual(gaps, [31, 61, 121, 241, 481, 601, 601, 601, 601])
        self.assertEqual((await c.recv_type("pair"))["unit"], "Hog 1-1")     # and it does go out

    async def test_pairing_line_is_prompt_again_after_a_link(self):
        self.hub.cfg["hub"]["pair_resend_s"] = 30
        c, _ = await self.dial()
        c.send({"type": "roster", "players": [self.player(2, "Hog 1-1")]})
        pair = await c.recv_type("pair")
        s = self.hub.slots[2]
        t0, mono = s.last_pair, time.monotonic()
        for dt in range(1, 300):                         # no link for five minutes: the wait has grown to 240 s
            self.hub.tick(t0 + dt, mono)
        self.assertEqual(round(s.last_pair - t0), 213)
        jet = await self.link(pair)                      # the pilot links, then loses the link
        jet.w.close()
        for _ in range(100):
            if s.client is None:
                break
            await asyncio.sleep(0.02)
        self.assertIsNone(s.client)
        sent = s.last_pair
        self.hub.tick(sent + 30, mono)
        self.assertEqual(s.last_pair, sent)              # not before pair_resend_s
        self.hub.tick(sent + 31, mono)
        self.assertEqual(s.last_pair, sent + 31)         # 31 s, not 241

    async def test_a_pairing_line_that_could_not_be_sent_is_not_counted(self):
        # The DCS server's link is away for five minutes (a restart). Nothing
        # reaches the pilot in that time, so the wait must not have grown: the
        # line goes out as soon as the server is back, and doubles from there.
        self.hub.cfg["hub"]["pair_resend_s"] = 30
        c, _ = await self.dial()
        c.send({"type": "roster", "players": [self.player(2, "Hog 1-1")]})
        await c.recv_type("pair")
        s = self.hub.slots[2]
        t0, mono = s.last_pair, time.monotonic()
        c.w.close()
        for _ in range(100):
            if not self.hub.status()["server_hook"]:
                break
            await asyncio.sleep(0.02)
        self.assertFalse(self.hub.status()["server_hook"])
        for dt in range(1, 301):
            self.hub.tick(t0 + dt, mono)
        self.assertEqual((s.pair_tries, s.last_pair), (0, t0))
        c2, _ = await self.dial()                        # the server is back
        self.hub.tick(t0 + 301, mono)
        self.assertEqual((await c2.recv_type("pair"))["unit"], "Hog 1-1")
        self.assertEqual((s.pair_tries, s.last_pair), (1, t0 + 301))
        self.hub.tick(t0 + 301 + 60, mono)
        self.assertEqual(s.last_pair, t0 + 301)          # the next one after 61 s, as after any first resend
        self.hub.tick(t0 + 301 + 61, mono)
        self.assertEqual((s.pair_tries, s.last_pair), (2, t0 + 362))

    async def test_pairing_wait_stays_at_ten_minutes_for_weeks(self):
        self.hub.cfg["hub"]["pair_resend_s"] = 30
        c, _ = await self.dial()
        c.send({"type": "roster", "players": [self.player(2, "Hog 1-1")]})
        await c.recv_type("pair")
        s = self.hub.slots[2]
        s.pair_tries = 5000                              # a slot held for a month
        sent, mono = s.last_pair, time.monotonic()
        self.hub.tick(sent + 600, mono)
        self.assertEqual(s.last_pair, sent)
        self.hub.tick(sent + 601, mono)
        self.assertEqual(s.last_pair, sent + 601)

    async def test_full_server_roster_fits(self):
        c, _ = await self.dial()
        c.send({"type": "roster", "players": [self.player(i, f"Uzi 1-1 unit number {i}") for i in range(2, 130)]})
        await c.recv_type("pair")
        self.assertEqual(len(self.hub.slots), 128)

    async def test_refusals(self):
        for kw, why in (({"remote": False}, "remote"), ({"token": "wrong"}, "token")):
            c, m = await self.dial(**kw)
            self.assertEqual(m["type"], "error", m)
            self.assertIn(why, m["reason"])
            self.assertIsNone(self.hub.server_hook)
        for weak in ("short", "change-me-to-a-long-random-string"):
            self.hub.cfg["hub"]["admin_token"] = weak
            c, m = await self.dial(token=weak)
            self.assertEqual(m["type"], "error", m)
            self.assertIn("admin_token", m["reason"])

    async def test_a_pilot_cannot_send_a_roster(self):
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 2, "Hog 1-1")
        c.send({"type": "roster", "players": []})
        await asyncio.sleep(0.2)
        self.assertEqual(set(self.hub.slots), {2})

    async def test_a_local_hook_replaces_the_far_one(self):
        c, _ = await self.dial()
        r, w = await self.server_hook()
        self.assertEqual((await self.read_json(r, "welcome"))["type"], "welcome")
        self.assertIsNone(await c.recv_type("never"))    # closed
        self.assertTrue(self.hub.status()["server_hook"])

    async def test_no_remote_login_without_tls(self):
        cfg = H.merge(H.DEFAULTS, {"hub": {"admin_token": "x" * 32}, "server_hook": {"remote": True}, "clients": {"tls": False}})
        with self.assertRaises(ValueError):
            H.Hub(cfg)

    def test_plain_hook_port_is_for_this_machine_and_lan(self):
        for ip, ok in (("127.0.0.1", True), ("192.168.1.5", True), ("203.0.113.9", False)):
            self.assertEqual(H.addr_allowed(ip, H.LAN_ALLOW), ok)


class EudTlsTest(HubBase):
    """TLS with client certificates on the EUD port, made by gen_eud_certs."""

    async def asyncSetUp(self):
        self.certs = tempfile.mkdtemp()
        self.files = H.gen_eud_certs(self.certs, "127.0.0.1", ["WARRIOR-21"], 8087)
        self.extra_cot = {"tls": True, **self.files}
        await super().asyncSetUp()

    def client_ctx(self, certs=None, name="WARRIOR-21", with_cert=True):
        """What a TAK client does: trust the hub's CA, offer its own .p12."""
        certs = certs or self.certs
        ctx = ssl.create_default_context(cafile=os.path.join(certs, "eud-ca.pem"))
        ctx.maximum_version = ssl.TLSVersion.TLSv1_2        # TABTAK speaks TLS 1.2 only
        if with_cert:
            pem = os.path.join(self.tmp, "client.pem")
            subprocess.run(["openssl", "pkcs12", "-in", os.path.join(certs, name, "tabtak-tak.p12"),
                            "-passin", "pass:tabtak", "-nodes", "-out", pem], check=True, capture_output=True)
            ctx.load_cert_chain(pem)
        return ctx

    async def test_tls_eud_nineline_by_dest_and_reply_chat(self):
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 2, "Hog 1-1")
        ppli = cot_ppli("DCS-Hog_1-1", "HOG 11", typ="a-f-A-M-F-A").replace(' endpoint="*:-1:stcp"', '')
        # The server certificate names the address, so hostname checking passes.
        er, ew = await asyncio.open_connection("127.0.0.1", self.ports["cot_tcp"], ssl=self.client_ctx())
        self.open.append(ew)
        ew.write(cot_ppli("TABTAK-jtac1", "WARRIOR 21").encode())
        await asyncio.sleep(0.2)
        c.send({"type": "cot_out", "xml": ppli})
        got = (await asyncio.wait_for(er.readuntil(b"</event>"), 3)).decode()
        self.assertIn('uid="DCS-Hog_1-1"', got)
        ew.write(cot_nineline("NL-1", dest_cs="HOG 11").encode())
        d = await c.recv_type("cot")
        self.assertIn("<nineline", d["xml"])
        c.send({"type": "cas_response", "ref": d["ref"], "response": "WILCO", "seconds": 4})
        chat = (await asyncio.wait_for(er.readuntil(b"</event>"), 3)).decode()
        self.assertIn('type="b-t-f"', chat)
        self.assertIn("Hog 1-1: WILCO, 9-line NL-1", chat)

    async def refused(self, ctx):
        try:
            er, ew = await asyncio.open_connection("127.0.0.1", self.ports["cot_tcp"], ssl=ctx)
            self.open.append(ew)
            # TLS 1.2 fails in the handshake; be safe if it only fails on read
            data = await asyncio.wait_for(er.read(100), 3)
        except (ssl.SSLError, ConnectionError):
            return True
        return data == b""

    async def test_tls_eud_needs_our_certificate(self):
        self.assertTrue(await self.refused(self.client_ctx(with_cert=False)))
        other = tempfile.mkdtemp()
        H.gen_eud_certs(other, "127.0.0.1", ["WARRIOR-21"], 8087)
        ctx = self.client_ctx(other)
        ctx.load_verify_locations(os.path.join(self.certs, "eud-ca.pem"))
        self.assertTrue(await self.refused(ctx))
        self.assertEqual(self.hub.cot_conns, [])

    async def test_eud_files(self):
        d = os.path.join(self.certs, "WARRIOR-21")
        self.assertEqual(sorted(os.listdir(d)), ["WARRIOR-21.p12", "tabtak-tak-ca.cer", "tabtak-tak.p12",
                                                 "tabtak-tak.txt", "truststore.p12"])
        with open(os.path.join(d, "tabtak-tak.txt"), encoding="ascii") as f:
            self.assertEqual(f.read().split(), ["host=127.0.0.1", "stream_port=8087", "role=west"])
        # A second JTAC later keeps the CA and server certificate.
        before = H.cert_pin(self.files["client_ca"]), H.cert_pin(self.files["cert"])
        H.gen_eud_certs(self.certs, "127.0.0.1", ["AXE"], 8087)
        self.assertEqual(before, (H.cert_pin(self.files["client_ca"]), H.cert_pin(self.files["cert"])))
        with self.assertRaises(SystemExit):
            H.gen_eud_certs(self.certs, "127.0.0.1", ["../x"], 8087)

    def test_client_ca_without_tls_is_refused(self):
        with self.assertRaises(SystemExit):
            H.make_cot_ssl(H.merge(H.DEFAULTS, {"cot_tcp": {"client_ca": "x.pem"}}))


FIXTURES = os.path.join(os.path.dirname(__file__), "..", "tests", "fixtures", "dcs")


class WireContractTest(HubBase):
    """The wire contract with ArmaTAK (docs/WIRE.md): ArmaTAK's own datagrams go
    into the hub, and the replies only the hub makes must match their files in
    tests/fixtures/dcs/replies/. UPDATE_FIXTURES=1 rewrites them."""

    def request(self, name):
        with open(os.path.join(FIXTURES, "requests", name + ".json"), encoding="utf-8") as f:
            m = json.load(f)
        if "received_ms" in m:
            m["received_ms"] = int(time.time() * 1000)
        return m

    def reply(self, name, got):
        got = dict(got, id=f"fixture-{name}")
        path = os.path.join(FIXTURES, "replies", name + ".json")
        if os.environ.get("UPDATE_FIXTURES"):
            with open(path, "w", encoding="utf-8", newline="\n") as f:
                f.write(json.dumps(got, indent=2, sort_keys=True) + "\n")
        with open(path, encoding="utf-8") as f:
            self.assertEqual(got, json.load(f), name)

    async def test_requests_are_routed(self):
        r, w = await self.server_hook()
        self.hub.rate = H.RateLimit(100)     # ten requests at once from one address
        c = await self.paired_client(r, w, 2, "Hog 1-1")
        for name in ("cas_request_direct", "cas_request_dest", "cas_request_keyhole", "cas_request_rotary",
                     "dl_message_chat", "dl_message_point", "dl_message_drop"):
            sent = self.request(name)
            self.jtac_send(sent)
            d = await c.recv_type("deliver")
            self.assertEqual(d["msg"]["id"], sent["id"], name)
        for name in ("dl_message_subscribe", "dl_message_subscribe_roster", "keepalive"):
            self.jtac_send(self.request(name))
        await asyncio.sleep(0.2)
        self.assertEqual(self.hub.stats["rejected_inputs"], 0)

    async def test_hub_replies(self):
        r, w = await self.server_hook()
        self.jtac_send(self.request("cas_request_broadcast") | {"reply_to": "port"})
        self.reply("cas_status_unassigned", await self.jtac.get(status="unassigned"))
        self.roster(w, [self.player(2, "Hog 1-1")])     # on the server, mod not linked
        await asyncio.sleep(0.2)
        self.jtac_send(self.request("cas_request_direct") | {"reply_to": "port"})
        self.reply("cas_status_fallback", await self.jtac.get(status="fallback"))
        self.roster(w, [self.player(2, "Hog 1-2")])     # the pilot changes slot
        self.reply("cas_status_cancelled", await self.jtac.get(status="cancelled"))


class FakeCloudTak:
    """Stands in for sadl_hub.http_json: a CloudTAK that grants and remembers leases."""

    def __init__(self):
        self.calls, self.leases, self.status, self.n = [], {}, 200, 0
        self.expiration = None   # None: now + the asked duration

    def __call__(self, method, url, token, body, timeout):
        self.calls.append((method, url, token, body))
        if token != "etl.HUBTOKEN":
            return 401, {"status": 401, "message": "Invalid Token"}
        if self.status != 200:
            if self.status == 0:
                raise OSError("no route to host")
            return self.status, {"status": self.status, "message": "Media Integration is not configured"}
        if method == "GET":
            lease = self.leases.get(url.rsplit("/", 1)[1])
            return (200, lease) if lease else (404, {"status": 404, "message": "not found"})
        self.n += 1
        path = f"0f8fad5b-d9cb-469f-a165-{self.n:012d}"
        exp = self.expiration or H.now_iso(time.time() + body["duration"])
        lease = {"id": self.n, "name": body["name"], "path": path, "expiration": exp, "stream_user": None,
                 "stream_pass": None, "read_user": None, "read_pass": None, "username": "host@example.com"}
        if body["secure"]:
            lease.update(stream_user="w", stream_pass="wp", read_user="r", read_pass="rp")
        self.leases[path] = lease
        return 200, lease


class VideoLeaseTest(HubBase):
    def cloudtak(self, **over):
        fake = FakeCloudTak()
        cfg = H.merge(H.DEFAULTS["video"], {"cloudtak_url": "https://map.example.com/", "cloudtak_token": "etl.HUBTOKEN", **over})
        self.hub.cfg["video"] = cfg
        self.hub.video = H.VideoLeases(cfg, self.tmp, http=fake)
        return fake

    async def test_off_without_settings(self):
        r, w = await self.server_hook()
        self.roster(w, [self.player(1, "Hog 1-1")])
        pair = await self.read_json(r, "pair")
        prefix, url, pin, code, unit = pair["line"].split("|")
        c = await WsClient.connect(self.ports["clients"])
        self.open.append(c.w)
        c.send({"type": "hello", "version": 1, "code": code, "unit": unit})
        self.assertIs((await c.recv())["video_lease"], False)
        c.send({"type": "video_lease"})
        m = await c.recv_type("video_lease")
        self.assertFalse(m["ok"])
        self.assertIn("no CloudTAK server", m["reason"])

    async def test_lease_granted_kept_and_token_stays(self):
        fake = self.cloudtak()
        r, w = await self.server_hook()
        self.roster(w, [self.player(1, "Hog 1-1", callsign="Hog 11")])
        pair = await self.read_json(r, "pair")
        prefix, url, pin, code, unit = pair["line"].split("|")
        c = await WsClient.connect(self.ports["clients"])
        self.open.append(c.w)
        c.send({"type": "hello", "version": 1, "code": code, "unit": unit})
        welcome = await c.recv()
        self.assertIs(welcome["video_lease"], True)
        c.send({"type": "video_lease", "player": "ignored"})
        m = await c.recv_type("video_lease")
        self.assertTrue(m["ok"], m)
        self.assertEqual(m["mediamtx"], {"host": "map.example.com", "path": "0f8fad5b-d9cb-469f-a165-000000000001",
                                         "srt_port": 8890, "rtsp_port": 8554})
        self.assertAlmostEqual(m["expires"], time.time() + 86400, delta=5)
        self.assertEqual(m["name"], "DCS TGP pilot1")
        self.assertNotIn("HUBTOKEN", json.dumps(m) + json.dumps(welcome))
        method, url, token, body = fake.calls[0]
        self.assertEqual((method, url, token), ("POST", "https://map.example.com/api/video/lease", "etl.HUBTOKEN"))
        self.assertEqual((body["duration"], body["name"], body["secure"], body["permanent"]), (86400, "DCS TGP pilot1", False, False))
        # START again: the same lease, checked with CloudTAK, no new one
        await asyncio.sleep(0)
        c.send({"type": "video_lease"})
        m2 = await c.recv_type("video_lease")
        self.assertEqual(m2["mediamtx"]["path"], m["mediamtx"]["path"])
        self.assertEqual([x[0] for x in fake.calls], ["POST", "GET"])
        # kept across a hub restart, and not in the event log
        kept = H.VideoLeases(self.hub.cfg["video"], self.tmp, http=fake)
        self.assertEqual(list(kept.leases), ["ucid:ucid1"])
        self.hub.events.f.flush()
        logged = open(self.hub.events.f.name, encoding="utf-8").read()
        self.assertIn('"video_lease"', logged)
        self.assertNotIn("0f8fad5b", logged)
        self.assertNotIn("HUBTOKEN", logged)
        st = self.hub.status()["video"]
        self.assertTrue(st["enabled"])
        self.assertEqual((st["granted"], st["leases"][0]["player"]), (1, "pilot1"))
        self.assertNotIn("0f8fad5b", json.dumps(st))
        self.assertNotIn("ucid1", json.dumps(st))

    async def test_lease_gone_or_running_out_is_replaced(self):
        fake = self.cloudtak(secure=True, media_host="video.example.com", srt_port=9000)
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 1, "Hog 1-1")
        c.send({"type": "video_lease"})
        m = await c.recv_type("video_lease")
        self.assertEqual((m["mediamtx"]["host"], m["mediamtx"]["srt_port"], m["mediamtx"]["publish_user"],
                          m["mediamtx"]["publish_pass"], m["mediamtx"]["read_user"], m["mediamtx"]["read_pass"]),
                         ("video.example.com", 9000, "w", "wp", "r", "rp"))
        fake.leases.clear()                                    # deleted in CloudTAK
        c.send({"type": "video_lease"})
        m2 = await c.recv_type("video_lease")
        self.assertNotEqual(m2["mediamtx"]["path"], m["mediamtx"]["path"])
        self.hub.video.leases["ucid:ucid1"]["expires"] = time.time() + 600   # under renew_min
        c.send({"type": "video_lease"})
        m3 = await c.recv_type("video_lease")
        self.assertNotEqual(m3["mediamtx"]["path"], m2["mediamtx"]["path"])
        self.assertEqual([x[0] for x in fake.calls], ["POST", "GET", "POST", "POST"])

    async def test_lease_follows_the_pilot_not_the_jet(self):
        fake = self.cloudtak()
        r, w = await self.server_hook()
        a = await self.paired_client(r, w, 1, "Hog 1-1")
        a.send({"type": "video_lease"})
        ma = await a.recv_type("video_lease")
        # another pilot takes the same jet: a lease of their own
        self.roster(w, [self.player(2, "Hog 1-1")])
        b = await self.link(await self.read_json(r, "pair"))
        b.send({"type": "video_lease"})
        mb = await b.recv_type("video_lease")
        self.assertTrue(ma["ok"] and mb["ok"])
        self.assertNotEqual(mb["mediamtx"]["path"], ma["mediamtx"]["path"])
        self.assertEqual(mb["name"], "DCS TGP pilot2")
        # the first pilot in a different jet: the lease they had
        self.roster(w, [self.player(2, "Hog 1-1"), self.player(1, "Hog 1-2")])
        a2 = await self.link(await self.read_json(r, "pair"))
        a2.send({"type": "video_lease"})
        ma2 = await a2.recv_type("video_lease")
        self.assertEqual(ma2["mediamtx"]["path"], ma["mediamtx"]["path"])
        self.assertEqual(len(fake.leases), 2)
        self.assertEqual(sorted(self.hub.video.leases), ["ucid:ucid1", "ucid:ucid2"])

    def test_pilot_key(self):
        k = H.VideoLeases.pilot_key
        self.assertEqual(k("abc", "Rob", "Hog 1-1"), "ucid:abc")
        self.assertEqual(k("abc", "Other", "Hog 1-2"), "ucid:abc")
        # no UCID: never shared between two names or two jets
        self.assertNotEqual(k("", "Rob", "Hog 1-1"), k("", "Bob", "Hog 1-1"))
        self.assertNotEqual(k("", "Rob", "Hog 1-1"), k("", "Rob", "Hog 1-2"))
        self.assertNotEqual(k("", "a", "b|c"), k("", "a|b", "c"))
        self.assertTrue(k("", "Rob", "Hog 1-1").startswith("anon:"))

    def test_leases_kept_per_jet_by_an_older_hub_are_not_handed_out(self):
        path = "0f8fad5b-d9cb-469f-a165-000000000009"
        cfg = H.merge(H.DEFAULTS["video"], {"cloudtak_url": "https://map.example.com", "cloudtak_token": "etl.T"})
        with open(os.path.join(self.tmp, "video-leases.json"), "w", encoding="utf-8") as f:
            json.dump({"server": "https://map.example.com",
                       "leases": {"Hog 1-1": {"path": path}, "ucid:ucid7": {"path": path}}}, f)
        self.assertEqual(list(H.VideoLeases(cfg, self.tmp, http=FakeCloudTak()).leases), ["ucid:ucid7"])

    async def test_each_pilot_their_own_lease(self):
        fake = self.cloudtak()
        r, w = await self.server_hook()
        self.roster(w, [self.player(1, "Hog 1-1"), self.player(2, "Hog 1-2")])
        a = await self.link(await self.read_json(r, "pair"))
        b = await self.link(await self.read_json(r, "pair"))
        a.send({"type": "video_lease"})
        b.send({"type": "video_lease"})
        ma, mb = await a.recv_type("video_lease"), await b.recv_type("video_lease")
        self.assertTrue(ma["ok"] and mb["ok"])
        self.assertNotEqual(ma["mediamtx"]["path"], mb["mediamtx"]["path"])
        self.assertEqual(len(fake.leases), 2)

    async def test_failures_reach_the_pilot_without_the_token(self):
        fake = self.cloudtak(rate_per_10s=10)
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 1, "Hog 1-1")
        fake.status = 400
        c.send({"type": "video_lease"})
        m = await c.recv_type("video_lease")
        self.assertEqual((m["ok"], m["reason"]), (False, "Media Integration is not configured"))
        fake.status = 0
        c.send({"type": "video_lease"})
        m = await c.recv_type("video_lease")
        self.assertIn("cannot reach CloudTAK", m["reason"])
        fake.status = 200
        self.hub.video.token = "etl.WRONG"
        c.send({"type": "video_lease"})
        m = await c.recv_type("video_lease")
        self.assertIn("refused the hub's API token", m["reason"])
        self.assertNotIn("WRONG", json.dumps(m))
        c.send({"type": "ping", "t": 1})
        self.assertEqual((await c.recv_type("pong"))["t"], 1)   # the link survives

    async def test_rate_limit(self):
        fake = self.cloudtak(rate_per_10s=2)
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 1, "Hog 1-1")
        for _ in range(3):
            c.send({"type": "video_lease"})
        got = [await c.recv_type("video_lease") for _ in range(3)]
        self.assertEqual(sorted(g["ok"] for g in got), [False, True, True])
        self.assertIn("too many", [g for g in got if not g["ok"]][0]["reason"])

    def test_settings_problems(self):
        v = H.VideoLeases(H.merge(H.DEFAULTS["video"], {"cloudtak_url": "map.example.com", "cloudtak_token": "t"}), self.tmp)
        self.assertIn("must look like", v.problem)
        v = H.VideoLeases(H.merge(H.DEFAULTS["video"], {"cloudtak_url": "https://map.example.com"}), self.tmp)
        self.assertIn("cloudtak_token", v.problem)
        v = H.VideoLeases(H.merge(H.DEFAULTS["video"], {"cloudtak_url": "https://map.example.com/api", "cloudtak_token": "t"}), self.tmp)
        self.assertFalse(v.enabled)


class PureTest(unittest.TestCase):
    def test_parse_iso(self):
        t = 1797991800
        for s in ("2026-12-23T02:10:00.123Z", "2026-12-23 02:10:00.5+00", "2026-12-22T22:10:00-04:00",
                  "2026-12-23T04:10:00+0200", "2026-12-23T02:10:00"):
            self.assertEqual(int(H.parse_iso(s)), t, s)
        self.assertIsNone(H.parse_iso("soon"))
        self.assertIsNone(H.parse_iso(None))

    def test_lease_answer_rejects_odd_paths(self):
        v = H.VideoLeases(H.merge(H.DEFAULTS["video"], {"cloudtak_url": "https://m.example.com", "cloudtak_token": "t"}),
                          tempfile.mkdtemp())
        for bad in ({"path": "a/b"}, {"path": "a?x=1"}, {"path": ""}, {}, None,
                    {"path": "ok", "expiration": "soon"}):
            with self.assertRaises(ValueError):
                v.accept(bad)
        self.assertIsNone(v.accept({"path": "ok", "expiration": None})["expires"])
        self.assertIsNone(v.accept({"path": "ok", "stream_user": 'a"b'})["stream_user"])

    def test_allow_lists(self):
        # N2: empty = no one, "any" = everyone, default = loopback + private LAN
        self.assertFalse(H.addr_allowed("127.0.0.1", []))
        self.assertTrue(H.addr_allowed("203.0.113.7", ["any"]))
        lan = H.DEFAULTS["jtac_udp"]["allow"]
        self.assertTrue(H.addr_allowed("127.0.0.1", lan))
        self.assertTrue(H.addr_allowed("192.168.1.20", lan))
        self.assertTrue(H.addr_allowed("::ffff:10.1.2.3", lan))
        self.assertFalse(H.addr_allowed("203.0.113.7", lan))
        self.assertFalse(H.addr_allowed("100.64.0.1", lan))       # CGNAT is not a LAN
        self.assertTrue(H.addr_allowed("203.0.113.7", ["203.0.113.0/24", "bad entry"]))
        self.assertEqual(H.DEFAULTS["cot_tcp"]["allow"], lan)

    def test_load_json_and_rate_table(self):
        self.assertEqual(H.load_json(b'{"a":[1,{"b":2}]}'), {"a": [1, {"b": 2}]})
        self.assertIsNone(H.load_json(b"\xff\xfe"))
        self.assertIsNone(H.load_json("[" * 100000))
        self.assertIsNone(H.load_json("[" * 40 + "]" * 40))
        self.assertIsNotNone(H.load_json("[" * 30 + "]" * 30))
        rl = H.RateLimit(2)
        for i in range(3000):
            rl.ok(f"k{i}", 100.0 + i)             # one hit each, 1 s apart
        self.assertLess(len(rl.hits), 1100)
        self.assertEqual([rl.ok("a", 5000.0), rl.ok("a", 5001.0), rl.ok("a", 5002.0)], [True, True, False])

    def test_cot_parse_rejects_bad_points(self):
        self.assertEqual(H.cot_parse(cot_ppli("u", "A"))["lat"], 42.1)
        for lat in ("abc", "nan", "inf", "91"):
            self.assertIsNone(H.cot_parse(cot_ppli("u", "A", lat=lat)), lat)
        self.assertIsNone(H.cot_parse('<!DOCTYPE e [<!ENTITY x "y">]>' + cot_ppli("u", "A")))

    def test_uid_matches_lua(self):
        self.assertEqual(H.cot_uid("Hog 1-1"), "DCS-Hog_1-1")
        self.assertEqual(H.cot_uid("Unit #1.a"), "DCS-Unit__1.a")

    def test_stream_split(self):
        ev, rest = H.split_cot_stream('<?xml version="1.0"?><event uid="a"></event><event uid="b">')
        self.assertEqual(ev, ['<event uid="a"></event>'])
        self.assertEqual(rest, '<event uid="b">')

    def test_ws_frame_roundtrip(self):
        async def go():
            r = asyncio.StreamReader()
            r.feed_data(H.ws_frame(1, b"x" * 300, mask=True))
            return await H.ws_read_frame(r)
        self.assertEqual(asyncio.run(go()), (1, b"x" * 300, True))

    def test_unmasked_client_frame_refused(self):
        async def go():
            r = asyncio.StreamReader()
            r.feed_data(H.ws_frame(1, b"hi"))
            await H.ws_read_frame(r)
        with self.assertRaises(H.WsClosed):
            asyncio.run(go())


HPP = '''class SRS_A3_Map {
    world = "Salkhad";
    mode = 0;
    shift[] = {"0.25000000","-0.10000000"};
};
'''


class PlacementHubTest(HubBase):
    def place(self, cot_frame="wgs84"):
        self.hub.placement = H.PL.parse_hpp(HPP)
        self.hub.cfg["cot_tcp"]["frame"] = cot_frame

    async def test_nineline_in_and_spi_back_in_the_arma_frame(self):
        self.place()
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 2, "Hog 1-1")
        req = self.cas("REQ-P1", "Hog 1-1")
        req["coord_frame"] = "arma:salkhad"
        self.jtac_send(req)
        m = (await c.recv_type("deliver"))["msg"]
        # the jet gets theatre coordinates and needs no map_coord
        self.assertEqual(m["coord_frame"], "wgs84")
        self.assertAlmostEqual(m["nineline"]["lat"], 42.4166667)
        self.assertAlmostEqual(m["nineline"]["lon"], 42.4)
        # and where the sender's map had it, for its magnetic variation
        self.assertEqual(m["sender_pos"], {"lat": 42.1666667, "lon": 42.5})
        # its SPI on that point comes back where the 9-line was
        c.send({"type": "spi", "lat": m["nineline"]["lat"], "lon": m["nineline"]["lon"], "source": "TGP"})
        spi = await self.jtac.get(type="spi")
        self.assertEqual(spi["coord_frame"], "arma:salkhad")
        self.assertAlmostEqual(spi["lat"], 42.1666667)
        self.assertAlmostEqual(spi["lon"], 42.5)

    async def test_theatre_sender_is_not_shifted(self):
        self.place()
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 2, "Hog 1-1")
        req = self.cas("REQ-P2", "Hog 1-1")
        req["coord_frame"] = "wgs84"
        self.jtac_send(req)
        m = (await c.recv_type("deliver"))["msg"]
        self.assertEqual(m["nineline"]["lat"], "42.1666667")
        c.send({"type": "spi", "lat": 42.5, "lon": 42.6})
        spi = await self.jtac.get(type="spi")
        self.assertEqual((spi["lat"], spi["coord_frame"]), (42.5, "wgs84"))

    async def test_dl_point_only_shifted_when_it_says_arma(self):
        self.place()
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 2, "Hog 1-1")
        point = {"type": "dl_message", "version": 1, "id": "PT-1", "kind": "point", "from": "WARRIOR",
                 "recipient": {"dcs_unit": "Hog 1-1"}, "lat": 32.0, "lon": 36.5}
        self.jtac_send(dict(point, coord_frame="arma:salkhad"))
        m = (await c.recv_type("deliver"))["msg"]
        self.assertEqual((m["lat"], m["lon"]), (32.25, 36.4))
        self.jtac_send(dict(point, id="PT-2"))           # the composer: already theatre
        m = (await c.recv_type("deliver"))["msg"]
        self.assertEqual((m["lat"], m["lon"]), (32.0, 36.5))

    async def test_other_terrain_is_refused(self):
        self.place()
        req = self.cas("REQ-P3", "Hog 1-1")
        req["coord_frame"] = "arma:altis"
        self.jtac_send(req)
        st = await self.jtac.get(type="cas_status", id="REQ-P3")
        self.assertEqual(st["status"], "rejected")
        self.assertIn("altis", st["reason"])

    async def test_arma_eud_gets_and_sends_arma_positions(self):
        self.place(cot_frame="arma")
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 2, "Hog 1-1")
        er, ew = await asyncio.open_connection("127.0.0.1", self.ports["cot_tcp"])
        self.open.append(ew)
        ew.write(cot_ppli("ANDROID-jtac1", "WARRIOR 21").encode())
        ew.write(cot_point("IP-1", "HAMMER", 42.0, 42.3).encode())
        await asyncio.sleep(0.2)
        c.send({"type": "cot_out", "xml": cot_ppli("DCS-Hog_1-1", "HOG 11", lat=42.25, lon=42.0, typ="a-f-A-M-F-A")})
        got = (await asyncio.wait_for(er.readuntil(b"</event>"), 3)).decode()
        self.assertIn('lat="42.0000000" lon="42.1000000"', got)
        self.assertIn('<_armatak coord_frame="arma:salkhad"/>', got)
        ew.write(cot_nineline("NL-P", dest_cs="HOG 11").encode())
        d = await c.recv_type("cot")
        self.assertIn('lat="42.4500000" lon="42.5000000"', d["xml"])     # 42.2 / 42.6 on the Arma map
        self.assertIn('lat="42.2500000" lon="42.2000000"', d["context"][0])
        self.assertEqual(d["sender_pos"], {"lat": 42.2, "lon": 42.6})

    async def test_roster_positions_in_each_subscribers_frame(self):
        self.place()
        r, w = await self.server_hook()
        c = await self.paired_client(r, w, 2, "Hog 1-1")
        c.send({"type": "cot_out", "xml": cot_ppli("DCS-Hog_1-1", "HOG 11", lat=42.25, lon=42.0, typ="a-f-A-M-F-A")})
        await asyncio.sleep(0.2)
        ask = {"type": "dl_message", "version": 1, "kind": "subscribe", "roster": True}
        self.jtac_send(ask)                                          # ArmaTAK: the input's frame
        jet = (await self.jtac.get(type="roster"))["jets"][0]
        self.assertEqual((jet["lat"], jet["lon"], jet["coord_frame"]), (42.0, 42.1, "arma:salkhad"))
        self.hub.roster_subs.clear()
        while not self.jtac.q.empty():
            self.jtac.q.get_nowait()
        self.jtac_send(dict(ask, coord_frame="wgs84"))
        jet = (await self.jtac.get(type="roster"))["jets"][0]
        self.assertEqual((jet["lat"], jet["lon"], jet["coord_frame"]), (42.25, 42.0, "wgs84"))


class PlacementFileTest(unittest.TestCase):
    def test_hpp_and_config(self):
        p = H.PL.parse_hpp("// made by Map-placement.html\n" + HPP)
        self.assertEqual((p.world, p.mode, p.dlat, p.dlon), ("salkhad", 0, 0.25, -0.1))
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, "SRS_A3_Map.hpp"), "w") as f:
                f.write(HPP)
            self.assertEqual(H.PL.load({"file": "SRS_A3_Map.hpp"}, d), p)
        self.assertEqual(H.PL.load({"world": "salkhad", "shift": [0.25, -0.1]}), p)
        self.assertIsNone(H.PL.load({"file": "", "world": "", "mode": 0, "shift": []}))
        for bad in ({"world": "salkhad"}, {"world": "a b", "shift": [0, 0]}, {"world": "vr", "shift": [999, 0]}):
            with self.assertRaises(ValueError):
                H.PL.load(bad)
        with self.assertRaises(ValueError):
            H.PL.parse_hpp("class Other {};")


class PausedConsole(logging.Handler):
    """Stands in for the hub's console window. While the gate is shut it is a
    window with a text selection open: a write to it waits."""

    def __init__(self, paused=True):
        super().__init__()
        self.gate, self.entered = threading.Event(), threading.Event()
        self.lines, self.records, self.writers = [], [], set()
        if not paused:
            self.gate.set()

    def emit(self, record):
        self.entered.set()
        self.gate.wait(30)
        self.lines.append(self.format(record))
        self.records.append(record)
        self.writers.add(threading.current_thread().name)


class ConsoleTest(unittest.TestCase):
    """The hub is one thread. On Windows a click in its console window starts
    a text selection, and the window takes no output until Enter is pressed.
    A log line written straight to it stopped the whole hub with it."""

    def through(self, writer):
        lg = logging.getLogger("sadl-hub-test-%d" % id(writer))
        lg.propagate = False
        lg.setLevel(logging.INFO)
        lg.addHandler(writer.handler)
        self.addCleanup(lg.removeHandler, writer.handler)
        return lg

    def test_a_paused_console_does_not_hold_the_hub(self):
        out = PausedConsole()
        self.addCleanup(out.gate.set)
        w = H.LogWriter([out], size=5)
        lg = self.through(w)
        lg.info("line 0")
        self.assertTrue(out.entered.wait(5), "the log thread never took the first line")
        t0 = time.monotonic()
        for i in range(1, 50):
            lg.info("line %d", i)
        self.assertLess(time.monotonic() - t0, 1.0)
        self.assertEqual(out.lines, [])                 # the window is still paused
        out.gate.set()                                  # Enter pressed
        deadline = time.monotonic() + 5
        while len(out.lines) < 6 and time.monotonic() < deadline:
            time.sleep(0.01)
        lg.info("after")
        w.stop()
        # line 0 was being written, five more were waiting; the other 44 could not be kept
        self.assertEqual(out.lines, [
            "line 0", "line 1", "line 2", "line 3", "line 4", "line 5",
            "44 log lines were not written: the console window was not taking them", "after"])

    def test_what_was_logged_is_written_before_the_hub_exits(self):
        out = PausedConsole(paused=False)
        w = H.LogWriter([out], size=500)
        lg = self.through(w)
        for i in range(300):
            lg.info("n%d", i)
        w.stop()
        self.assertEqual(len(out.lines), 300)
        self.assertEqual(out.lines[0], "n0")
        self.assertEqual(out.lines[299], "n299")
        self.assertEqual(out.lines, sorted(out.lines, key=lambda x: int(x[1:])))
        self.assertEqual(out.writers, {"hub-log"})

    def test_exit_does_not_wait_for_a_paused_console(self):
        # 3 lines waiting leave room for the stop mark; 20 do not
        for waiting in (3, 20):
            out = PausedConsole()
            self.addCleanup(out.gate.set)
            w = H.LogWriter([out], size=5)
            lg = self.through(w)
            lg.info("first")
            self.assertTrue(out.entered.wait(5))
            for i in range(waiting):
                lg.info("line %d", i)
            t0 = time.monotonic()
            w.stop(wait_s=0.2)
            self.assertLess(time.monotonic() - t0, 2.0, waiting)
            lg.info("logged after the stop")            # must not raise or wait

    def test_stop_says_whether_the_log_was_written(self):
        out = PausedConsole(paused=False)
        w = H.LogWriter([out], size=5)
        self.through(w).info("one")
        self.assertIs(w.stop(), True)
        self.assertEqual(out.lines, ["one"])
        # a window that takes nothing: 3 lines waiting leave room for the stop mark; 20 do not
        for waiting in (3, 20):
            out = PausedConsole()
            self.addCleanup(out.gate.set)
            w = H.LogWriter([out], size=5)
            lg = self.through(w)
            lg.info("first")
            self.assertTrue(out.entered.wait(5))
            for i in range(waiting):
                lg.info("line %d", i)
            self.assertIs(w.stop(wait_s=0.2), False, waiting)

    def test_stop_waits_for_a_console_that_is_only_slow(self):
        # the window takes output again 0.3 s after the stop is asked for, with
        # the queue full: what was waiting is written, and stop says so
        out = PausedConsole()
        self.addCleanup(out.gate.set)
        w = H.LogWriter([out], size=5)
        lg = self.through(w)
        lg.info("line 0")
        self.assertTrue(out.entered.wait(5))
        for i in range(1, 6):
            lg.info("line %d", i)
        opener = threading.Timer(0.3, out.gate.set)
        opener.start()
        self.addCleanup(opener.cancel)
        self.assertIs(w.stop(wait_s=5), True)
        self.assertEqual(out.lines, ["line 0", "line 1", "line 2", "line 3", "line 4", "line 5"])

    # The hub's real main() in a process of its own. `ends` is how the hub
    # stops after it has logged `lines` lines; `read` is whether anything takes
    # what it writes to its window (here: its error output, a pipe).
    def run_hub(self, ends, lines, read):
        code = (
            "import asyncio, sys\n"
            "sys.path.insert(0, sys.argv[1])\n"
            "import sadl_hub as H\n"
            "async def hub_runs(cfg):\n"
            "    for i in range(int(sys.argv[3])):\n"
            "        H.log.info('line %d %s', i, 'x' * 200)\n"
            "    await asyncio.sleep(0.3)\n"
            "    if sys.argv[2] in ('ctrl-c', 'ctrl-c-twice'): raise KeyboardInterrupt\n"
            "    if sys.argv[2] == 'error': raise RuntimeError('the hub broke')\n"
            "    if sys.argv[2] == 'refused': raise SystemExit('set this right in the config')\n"
            "def again(self, wait_s=2.0): raise KeyboardInterrupt\n"
            "if sys.argv[2] == 'ctrl-c-twice': H.LogWriter.stop = again     # pressed again while the log is waited for\n"
            "H.amain = hub_runs\n"
            "H.load_config = lambda path: H.merge(H.DEFAULTS, {'hub': {'admin_token': 'x'}})\n"
            "H.main([])\n")
        p = subprocess.Popen([sys.executable, "-c", code, os.path.dirname(os.path.abspath(__file__)), ends, str(lines)],
                             stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        try:
            if read:
                err = p.communicate(timeout=60)[1].decode()
                return p.returncode, err
            try:
                return p.wait(timeout=20), None         # nothing reads the pipe: it fills, and writes to it wait
            except subprocess.TimeoutExpired:
                self.fail("the hub did not exit (%s): it waited for a window that takes no output" % ends)
        finally:
            if p.poll() is None:
                p.kill()
                p.wait(10)
            p.stderr.close()

    def test_the_hub_exits_while_its_window_takes_nothing(self):
        # 6000 lines of 200 characters fill any pipe; the log thread is held in a
        # write for good. Ctrl+C (once, or again while the hub waits for its log),
        # an error and a refused setting must still end the hub.
        for ends, expect in (("ctrl-c", 0), ("ctrl-c-twice", 0), ("error", 1), ("refused", 1)):
            code, _ = self.run_hub(ends, 6000, read=False)
            self.assertEqual(code, expect, ends)

    def test_the_hub_ends_as_before_while_its_window_takes_output(self):
        code, err = self.run_hub("ctrl-c", 40, read=True)
        self.assertEqual(code, 0, err)
        self.assertEqual(len(re.findall(r"INFO line \d+ x{200}", err)), 40, err)
        self.assertIn("INFO line 39 " + "x" * 200, err.splitlines()[-1])
        code, err = self.run_hub("error", 40, read=True)
        self.assertEqual(code, 1, err)
        self.assertIn("INFO line 39 ", err)
        self.assertIn("Traceback (most recent call last)", err)
        self.assertEqual(err.splitlines()[-1], "RuntimeError: the hub broke")
        code, err = self.run_hub("refused", 40, read=True)
        self.assertEqual(code, 1, err)
        self.assertEqual(err.splitlines()[-1], "set this right in the config")

    def test_a_line_keeps_its_own_time_and_its_traceback(self):
        out = PausedConsole()
        self.addCleanup(out.gate.set)
        w = H.LogWriter([out], size=50)
        lg = self.through(w)
        try:
            1 / 0
        except ZeroDivisionError:
            lg.exception("routing failed")
        logged = time.time()
        time.sleep(0.3)                                 # the window stays paused for a while
        out.gate.set()
        w.stop()
        self.assertEqual(len(out.records), 1)
        self.assertLessEqual(out.records[0].created, logged)
        self.assertTrue(out.lines[0].startswith("routing failed\nTraceback (most recent call last)"), out.lines[0])
        self.assertIn("ZeroDivisionError: division by zero", out.lines[0])

    def test_the_running_hub_logs_from_a_thread_of_its_own(self):
        out = PausedConsole(paused=False)
        root = logging.getLogger()
        handlers, level = root.handlers[:], root.level

        def console(**kw):                              # in place of logging.basicConfig: the console
            root.addHandler(out)
            root.setLevel(logging.INFO)

        async def hub_runs(cfg):
            H.log.info("from the hub")

        try:
            # os._exit is the hub's way out when its window holds the log; here it would end the tests
            with mock.patch.object(H, "amain", hub_runs), mock.patch.object(logging, "basicConfig", console), \
                    mock.patch.object(H, "load_config", lambda path: H.merge(H.DEFAULTS, {"hub": {"admin_token": "x"}})), \
                    mock.patch.object(os, "_exit", side_effect=AssertionError("the hub left without Python's own exit")):
                H.main([])
            self.assertEqual(out.lines, ["from the hub"])
            self.assertEqual(out.writers, {"hub-log"})
            self.assertEqual(root.handlers, handlers + [out])   # as it was, once the hub has stopped
        finally:
            root.removeHandler(out)
            root.setLevel(level)

    def test_mouse_selection_is_switched_off_and_given_back(self):
        # 0x1F7 is what a new Windows console window reports: QuickEdit (0x40) with
        # the extended flags (0x80); Windows ignores a change to 0x40 without 0x80.
        for mode, expect, back in ((0x1F7, 0x1B7, 0x1F7), (0x47, 0x87, 0xC7)):
            sets = []
            self.assertEqual(H.quick_edit_off(lambda: mode, lambda m: sets.append(m) or True), back)
            self.assertEqual(sets, [expect])
        for mode, why in ((0x1B7, "already off"), (None, "no console window")):
            sets = []
            self.assertIsNone(H.quick_edit_off(lambda: mode, lambda m: sets.append(m) or True), why)
            self.assertEqual(sets, [], why)
        self.assertIsNone(H.quick_edit_off(lambda: 0x1F7, lambda m: False), "the console refused")

    def test_mouse_selection_is_given_back_however_the_hub_ends(self):
        # A console window that the hub was started in outlives the hub. Ctrl+C a
        # second time, while the hub waited for its log, used to leave selection
        # switched off in it. The console here is a stand-in that reports what a
        # new window does (0x1F7).
        class Left(Exception):
            pass

        real_stop = H.LogWriter.stop

        def nothing_taken(self, wait_s=2.0):            # the window holds the log
            real_stop(self, wait_s)
            return False

        def again(self, wait_s=2.0):                    # Ctrl+C while the log is waited for
            real_stop(self, wait_s)
            raise KeyboardInterrupt

        async def hub_runs(cfg):
            raise KeyboardInterrupt

        def leave(code):
            raise Left(code)

        root = logging.getLogger()
        handlers = root.handlers[:]
        for name, stop, leaves in (("the window takes output", real_stop, False),
                                   ("the window takes nothing", nothing_taken, True),
                                   ("Ctrl+C again", again, True)):
            mode, sets = [0x1F7], []

            def set_mode(m):
                sets.append(m)
                mode[0] = m
                return True

            left = False
            try:
                with mock.patch.object(H, "console_input", lambda: ((lambda: mode[0]), set_mode)), \
                        mock.patch.object(H.LogWriter, "stop", stop), mock.patch.object(H, "amain", hub_runs), \
                        mock.patch.object(logging, "basicConfig", lambda **kw: None), \
                        mock.patch.object(H, "load_config", lambda path: H.merge(H.DEFAULTS, {"hub": {"admin_token": "x"}})), \
                        mock.patch.object(os, "_exit", leave):
                    try:
                        H.main([])
                    except Left as e:
                        left = True
                        self.assertEqual(e.args, (0,), name)
            finally:
                for h in root.handlers[:]:
                    if h not in handlers:
                        root.removeHandler(h)
                for h in handlers:
                    if h not in root.handlers:
                        root.addHandler(h)
            self.assertEqual(left, leaves, name)
            self.assertEqual(sets, [0x1B7, 0x1F7], name)    # off while the hub ran, then as it was found
            self.assertEqual(mode[0], 0x1F7, name)

    @unittest.skipUnless(os.name == "nt", "needs a Windows console")
    def test_the_real_windows_console(self):
        # A child with a console window of its own (kept hidden) switches selection
        # on, lets the hub switch it off, and hands the mode back.
        code = (
            "import json, sys\n"
            "sys.path.insert(0, sys.argv[1])\n"
            "import sadl_hub as H\n"
            "get, set_mode = H.console_input()\n"
            "r = {'console': get is not None}\n"
            "if get:\n"
            "    set_mode(get() | 0x40 | 0x80)\n"
            "    r['on'] = get()\n"
            "    r['was'] = H.quick_edit_off(get, set_mode)\n"
            "    r['off'] = get()\n"
            "    set_mode(r['was'])\n"
            "    r['back'] = get()\n"
            "json.dump(r, open(sys.argv[2], 'w'))\n")
        si = subprocess.STARTUPINFO()
        si.dwFlags |= subprocess.STARTF_USESHOWWINDOW
        si.wShowWindow = 0                              # SW_HIDE
        with tempfile.TemporaryDirectory() as d:
            res = os.path.join(d, "console.json")
            subprocess.run([sys.executable, "-c", code, os.path.dirname(os.path.abspath(__file__)), res],
                           creationflags=subprocess.CREATE_NEW_CONSOLE, startupinfo=si, timeout=60, check=True)
            with open(res) as f:
                r = json.load(f)
        self.assertTrue(r["console"], "the child had no console")
        self.assertEqual(r["on"] & 0xC0, 0xC0, r)
        self.assertEqual(r["was"], r["on"], r)
        self.assertEqual(r["off"], r["on"] & ~0x40, r)
        self.assertEqual(r["back"], r["on"], r)


if __name__ == "__main__":
    unittest.main()
