"""The hub's TAK Server link against a stand-in TAK Server on localhost.

The stand-in does what the real server does that the link depends on: TLS that
demands a client certificate from its CA, one contact per connection (the first
event with an endpoint), delivery by <marti><dest> with <marti> removed, and
everything else to all other connections.

usage: python -m unittest hub/test_tak_server.py   (needs openssl on PATH)
"""
import asyncio
import os
import re
import ssl
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET

sys.path.insert(0, os.path.dirname(__file__))
import sadl_hub as H          # noqa: E402
import tak_server as T        # noqa: E402
import test_hub as base       # noqa: E402


def openssl(*args, cwd):
    subprocess.run(["openssl", *args], cwd=cwd, check=True, capture_output=True)


def make_pki(d):
    """A CA, a server certificate for 127.0.0.1 and a client certificate."""
    ec = ["-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes"]
    openssl("req", "-x509", *ec, "-keyout", "ca.key", "-out", "ca.pem", "-days", "2", "-subj", "/CN=test-ca", cwd=d)
    for name, ext in (("server", "subjectAltName=IP:127.0.0.1"), ("client", "extendedKeyUsage=clientAuth")):
        openssl("req", *ec, "-keyout", f"{name}.key", "-out", f"{name}.csr", "-subj", f"/CN={name}", cwd=d)
        with open(os.path.join(d, name + ".ext"), "w") as f:
            f.write(ext + "\n")
        openssl("x509", "-req", "-in", f"{name}.csr", "-CA", "ca.pem", "-CAkey", "ca.key", "-CAcreateserial",
                "-out", f"{name}.pem", "-days", "2", "-extfile", f"{name}.ext", cwd=d)


class Peer:
    def __init__(self, writer):
        self.w, self.uid, self.callsign = writer, "", ""
        self.got = []

    def __repr__(self):
        return f"<{self.callsign or 'no contact'}>"


class StandInTakServer:
    def __init__(self):
        self.peers: list[Peer] = []
        self.received = []          # (peer, xml), pings left out
        self.broadcasts = True      # False: nothing sent to everyone is delivered

    async def start(self, d):
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(os.path.join(d, "server.pem"), os.path.join(d, "server.key"))
        ctx.load_verify_locations(os.path.join(d, "ca.pem"))
        ctx.verify_mode = ssl.CERT_REQUIRED
        self.server = await asyncio.start_server(self.on_conn, "127.0.0.1", 0, ssl=ctx)
        self.port = self.server.sockets[0].getsockname()[1]

    async def stop(self):
        self.server.close()
        for p in list(self.peers):
            p.w.close()

    async def on_conn(self, reader, writer):
        peer, buf = Peer(writer), ""
        self.peers.append(peer)
        try:
            while True:
                data = await reader.read(65536)
                if not data:
                    break
                events, buf = H.split_cot_stream(buf + data.decode())
                for x in events:
                    self.on_event(peer, x)
        except OSError:
            pass
        finally:
            self.peers.remove(peer)
            writer.close()

    def on_event(self, peer, xml):
        root = ET.fromstring(xml)
        if root.get("type") == "t-x-c-t":
            peer.w.write(b'<event version="2.0" uid="pong" type="t-x-c-t-r"><point lat="0" lon="0" hae="0" '
                         b'ce="0" le="0"/><detail/></event>')
            return
        self.received.append((peer, xml))
        contact = root.find("detail/contact")
        if not peer.uid and contact is not None and contact.get("endpoint"):
            peer.uid, peer.callsign = root.get("uid"), contact.get("callsign")
        dests = root.findall("detail/marti/dest")
        out = re.sub(r"<marti>.*?</marti>", "", xml).encode()
        if dests:
            to = [p for p in self.peers if any(d.get("uid") == p.uid and p.uid or
                                               d.get("callsign") == p.callsign and p.callsign for d in dests)]
        else:
            to = [p for p in self.peers if p is not peer] if self.broadcasts else []
        for p in to:
            p.got.append(xml)
            p.w.write(out)


class Eud:
    """An ATAK user connected to the stand-in server."""

    async def connect(self, port, d, uid, callsign):
        ctx = ssl.create_default_context(cafile=os.path.join(d, "ca.pem"))
        ctx.verify_flags &= ~getattr(ssl, "VERIFY_X509_STRICT", 0)
        ctx.load_cert_chain(os.path.join(d, "client.pem"), os.path.join(d, "client.key"))
        self.r, self.w = await asyncio.open_connection("127.0.0.1", port, ssl=ctx)
        self.uid, self.callsign = uid, callsign
        self.w.write(base.cot_ppli(uid, callsign).encode())

    def send(self, xml):
        self.w.write(xml.encode())

    async def until(self, text, timeout=3):
        async def one():
            while True:
                x = (await self.r.readuntil(b"</event>")).decode()
                if text in x:
                    return x
        return await asyncio.wait_for(one(), timeout)


def nineline(uid, *dests, creator="ANDROID-jtac1"):
    x = base.cot_nineline(uid)
    x = x.replace("<nineline ", f'<creator uid="{creator}" callsign="WARRIOR 21"/><nineline ')
    if dests:
        marti = "".join(f'<dest callsign="{d}"/>' for d in dests)
        x = x.replace("</detail>", f"<marti>{marti}</marti></detail>")
    return x


class TakServerTest(base.HubBase):
    async def asyncSetUp(self):
        await super().asyncSetUp()
        self.collect, T.COLLECT_S = T.COLLECT_S, 0.3
        self.pki = tempfile.mkdtemp()
        make_pki(self.pki)
        self.tak = StandInTakServer()
        await self.tak.start(self.pki)
        self.hub.cfg["tak_server"] = self.tak_cfg()
        self.hub.start_tak(self.hub.cfg["tak_server"])
        self.hook_r, self.hook_w = await self.server_hook()
        self.players = []
        self.eud = Eud()
        await self.eud.connect(self.tak.port, self.pki, "ANDROID-jtac1", "WARRIOR 21")
        self.open.append(self.eud.w)
        await self.wait(lambda: self.hub.tak.listener.up, "listener")

    async def asyncTearDown(self):
        T.COLLECT_S = self.collect
        await super().asyncTearDown()
        await self.tak.stop()

    def tak_cfg(self, **over):
        p = lambda n: os.path.join(self.pki, n)
        return {**H.DEFAULTS["tak_server"], "enabled": True, "host": "127.0.0.1", "port": self.tak.port,
                "cert": p("client.pem"), "key": p("client.key"), "ca": p("ca.pem"), **over}

    async def wait(self, cond, what, timeout=4):
        for _ in range(int(timeout / 0.02)):
            if cond():
                return
            await asyncio.sleep(0.02)
        self.fail("timed out waiting for " + what)

    def ppli(self, unit, callsign):
        return base.cot_ppli(H.cot_uid(unit), callsign, typ="a-f-A-M-F-A").replace(' endpoint="*:-1:stcp"', "")

    async def jet(self, pid, unit, callsign, side=2):
        """A linked jet whose PPLI has reached the server on its own connection."""
        self.players.append(self.player(pid, unit, side=side))
        self.roster(self.hook_w, self.players)
        pair = None
        while not pair or pair["unit"] != unit:
            pair = await self.read_json(self.hook_r, "pair")
        c = await self.link(pair)
        c.send({"type": "cot_out", "xml": self.ppli(unit, callsign)})
        if side == 2:
            await self.wait(lambda: any(p.callsign == callsign for p in self.tak.peers), callsign)
        return c

    async def heard(self, c, unit, callsign):
        """The jet's next PPLI, which the listener gets as a broadcast."""
        c.send({"type": "cot_out", "xml": self.ppli(unit, callsign)})
        await self.wait(lambda: self.hub.tak.status()["hearing"], "the listener to hear a jet")

    async def nothing(self, c, typ="cot", timeout=0.8):
        with self.assertRaises(asyncio.TimeoutError):
            await c.recv_type(typ, timeout=timeout)

    async def test_ppli_and_spi_out(self):
        c = await self.jet(2, "Hog 1-1", "HOG 11")
        got = await self.eud.until('uid="DCS-Hog_1-1"')
        self.assertIn('callsign="HOG 11"', got)
        self.assertIn('endpoint="*:-1:stcp"', got)
        spi = base.cot_ppli("DCS-Hog_1-1.SPI", "HOG 11 SPI", typ="b-m-p-s-p-i").replace(' endpoint="*:-1:stcp"', "")
        c.send({"type": "cot_out", "xml": spi})
        await self.eud.until('uid="DCS-Hog_1-1.SPI"')
        jet = [p for p in self.tak.peers if p.uid == "DCS-Hog_1-1"]
        self.assertEqual([p.callsign for p in jet], ["HOG 11"])    # one contact, the jet, not its SPI

    async def test_nineline_to_one_jet_and_the_reply(self):
        c1 = await self.jet(2, "Hog 1-1", "HOG 11")
        c2 = await self.jet(3, "Hog 1-2", "HOG 12")
        await self.heard(c1, "Hog 1-1", "HOG 11")
        self.eud.send(base.cot_point("IP-1", "HAMMER", 42.0, 42.3))
        self.eud.send(nineline("NL-1", "HOG 11"))
        d = await c1.recv_type("cot")
        self.assertIn("<nineline", d["xml"])
        await self.nothing(c2)
        c1.send({"type": "cas_response", "ref": d["ref"], "response": "WILCO", "seconds": 4})
        chat = await self.eud.until('type="b-t-f"')
        self.assertIn("Hog 1-1: WILCO, 9-line NL-1", chat)
        sent = [x for _, x in self.tak.received if 'type="b-t-f"' in x]
        self.assertIn('<dest uid="ANDROID-jtac1"/>', sent[0])      # addressed, so only the sender gets it

    async def test_nineline_to_two_jets(self):
        c1 = await self.jet(2, "Hog 1-1", "HOG 11")
        c2 = await self.jet(3, "Hog 1-2", "HOG 12")
        await self.heard(c1, "Hog 1-1", "HOG 11")
        self.eud.send(nineline("NL-2", "HOG 11", "HOG 12"))
        await c1.recv_type("cot")
        await c2.recv_type("cot")
        await self.nothing(c1)

    async def test_broadcast_nineline_tasks_no_jet(self):
        c1 = await self.jet(2, "Hog 1-1", "HOG 11")
        c2 = await self.jet(3, "Hog 1-2", "HOG 12")
        await self.heard(c1, "Hog 1-1", "HOG 11")
        self.eud.send(nineline("NL-3"))
        chat = await self.eud.until('type="b-t-f"')
        self.assertIn("UNASSIGNED", chat)
        await self.nothing(c1)
        await self.nothing(c2, timeout=0.3)
        self.assertEqual(len(self.hub.unassigned), 1)

    async def test_nothing_tasked_while_the_listener_hears_no_broadcasts(self):
        self.tak.broadcasts = False
        c = await self.jet(2, "Hog 1-1", "HOG 11")
        self.eud.send(nineline("NL-4", "HOG 11"))
        chat = await self.eud.until('type="b-t-f"')
        self.assertIn("NOT TASKED", chat)
        await self.nothing(c)

    async def test_coalition_and_leaving_the_slot(self):
        await self.jet(2, "Hog 1-1", "HOG 11")
        red = await self.jet(3, "Su 1-1", "SU 11", side=1)
        red.send({"type": "cot_out", "xml": self.ppli("Su 1-1", "SU 11")})
        await asyncio.sleep(0.3)
        self.assertEqual(list(self.hub.tak.jets), ["Hog 1-1"])
        self.roster(self.hook_w, [self.players[1]])
        await self.wait(lambda: not any(p.callsign == "HOG 11" for p in self.tak.peers), "the jet to leave")

    async def test_delete_reaches_the_server_when_the_pilot_leaves(self):
        await self.jet(2, "Hog 1-1", "HOG 11")
        self.roster(self.hook_w, [])
        got = await self.eud.until('uid="DCS-Hog_1-1.delete"')
        self.assertIn('type="t-x-d-d"', got)
        self.assertIn('<link uid="DCS-Hog_1-1" type="a-f-A-M-F-A"', got)
        await self.wait(lambda: not any(p.callsign == "HOG 11" for p in self.tak.peers), "the jet to leave")

    async def test_reconnects(self):
        await self.jet(2, "Hog 1-1", "HOG 11")
        for p in list(self.tak.peers):
            if p.callsign == "HOG 11":
                p.w.close()
        await self.wait(lambda: not any(p.callsign == "HOG 11" for p in self.tak.peers), "the drop")
        await self.wait(lambda: any(p.callsign == "HOG 11" for p in self.tak.peers), "the reconnect")

    async def test_bad_config_leaves_the_hub_running(self):
        await self.hub.tak.stop()
        self.hub.tak = None
        for bad in ({"ca": ""}, {"cert": os.path.join(self.pki, "nope.pem")}, {"key": os.path.join(self.pki, "ca.key")}):
            with self.assertLogs("sadl-hub", "ERROR"):
                self.hub.start_tak(self.tak_cfg(**bad))
            self.assertIsNone(self.hub.tak)
        self.assertIsNone(self.hub.status()["tak_server"])


class SenderTest(unittest.TestCase):
    def of(self, detail, cache=None):
        ev = H.cot_parse(f'<event uid="x" type="b"><point lat="1" lon="1"/><detail>{detail}</detail></event>')
        return T.sender_of(ev, cache or {})

    def test_sender(self):
        self.assertEqual(self.of('<creator uid="A" callsign="ONE"/>'), ("A", "ONE"))
        self.assertEqual(self.of('<link uid="B" relation="p-p" parent_callsign="TWO"/>'), ("B", "TWO"))
        self.assertEqual(self.of('<link uid="C" relation="p-p"/>', {"C": {"callsign": "THREE"}}), ("C", "THREE"))
        self.assertEqual(self.of(""), ("", ""))


def load_tests(loader, tests, pattern):
    """Only this file's tests: importing test_hub must not run its own again."""
    suite = unittest.TestSuite()
    for case in (TakServerTest, SenderTest):
        suite.addTests(loader.loadTestsFromTestCase(case))
    return suite


if __name__ == "__main__":
    unittest.main()
