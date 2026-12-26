"""TAK Server input and output for the gateway hub (docs/hub.md, "TAK Server").

The hub connects OUT to a TAK Server's TLS streaming port with a client
certificate:

  * one connection per linked jet. A TAK Server ties one contact (uid and
    callsign) to a connection, so this is what lets a JTAC send a 9-line to one
    jet. The jet's PPLI and SPI go out on it.
  * one "listener" connection that never announces a contact. It receives only
    what was sent to everyone.

A TAK Server removes <marti> before it delivers, so the XML does not say whom a
message was for. The connections that received it do: a 9-line the listener
also got was sent to everyone, one that only jets got was sent to those jets.
That is only safe while the listener is known to hear broadcasts, so it must
have heard one of the hub's own jets' PPLI lately, or nothing is tasked.

sadl_hub.py owns routing; this module only moves CoT.
"""
from __future__ import annotations

import asyncio
import datetime as dt
import logging
import re
import ssl
import time
from typing import Any, Callable, Optional
from xml.sax.saxutils import quoteattr

log = logging.getLogger("sadl-hub.tak")

COLLECT_S = 1.5         # how long one 9-line is gathered across the connections
HEARD_S = 30.0          # the listener must have heard a jet's PPLI this recently
REPEAT_S = 10.0         # copies of a handled 9-line are ignored this long
PPLI_FRESH_S = 10.0     # a PPLI older than this is not sent on a new connection
MAX_BUFFER = 1024 * 1024
MAX_EVENT = 64 * 1024
MAX_CACHE = 5000
MAX_WAITING = 200


def make_context(cfg: dict) -> ssl.SSLContext:
    """TLS to the server: its CA is always checked, the hub shows its client certificate."""
    for k in ("host", "cert", "key", "ca"):
        if not str(cfg.get(k) or "").strip():
            raise ValueError(f"tak_server.{k} is not set")
    ctx = ssl.create_default_context(cafile=cfg["ca"])
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    # Certificates from TAK Server's own scripts are not strict RFC 5280
    ctx.verify_flags &= ~getattr(ssl, "VERIFY_X509_STRICT", 0)
    ctx.check_hostname = bool(cfg.get("check_hostname", True))
    ctx.load_cert_chain(cfg["cert"], cfg["key"], password=str(cfg.get("key_password") or ""))
    return ctx


def _stamp(t: float) -> str:
    return dt.datetime.fromtimestamp(t, dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"


def ping(uid: str) -> str:
    t = time.time()
    return (f'<event version="2.0" uid={quoteattr(uid + "-ping")} type="t-x-c-t" how="m-g" time="{_stamp(t)}" '
            f'start="{_stamp(t)}" stale="{_stamp(t + 30)}">'
            '<point lat="0.0" lon="0.0" hae="0.0" ce="9999999.0" le="9999999.0"/><detail/></event>')


def sender_of(ev: dict, cache: dict) -> tuple[str, str]:
    """(uid, callsign) of whoever made a 9-line. The server strips the routing,
    so this comes from the event: <creator>, else the parent <link>."""
    det = ev["root"].find("detail")
    uid = callsign = ""
    if det is not None:
        c = det.find(".//creator")
        if c is not None:
            uid, callsign = c.get("uid", ""), c.get("callsign", "")
        if not uid:
            for link in det.findall("link"):
                if link.get("relation") == "p-p" and link.get("uid"):
                    uid, callsign = link.get("uid"), link.get("parent_callsign", "")
                    break
    if uid and not callsign:
        callsign = (cache.get(uid) or {}).get("callsign", "")
    return uid, callsign


class Sender:
    """Stands in for an EUD connection in Hub.cot_nineline."""

    def __init__(self, uid: str, callsign: str, coalition: Optional[int]):
        self.uids = {uid} if uid else set()
        self.callsign = callsign or "JTAC"
        self.peer = f"{uid or callsign or 'tak'}:tak"      # the rate limit is per sender
        self.coalition = coalition
        self.source = {"kind": "tak", "uid": uid, "callsign": self.callsign, "peer": self.peer}


class Connection:
    """One stream to the server, reconnected until closed. unit None = listener."""

    def __init__(self, link: "TakServerLink", unit: Optional[str]):
        self.link, self.unit = link, unit
        self.name = f"jet {unit}" if unit else "listener"
        self.writer: Optional[asyncio.StreamWriter] = None
        self.registered = False      # jets: a PPLI has gone out on this stream
        self.ppli: tuple[float, str] = (0.0, "")
        self.heard = 0.0             # listener: when it last heard one of our jets
        self.closed = False
        self.task = asyncio.ensure_future(self.run())

    @property
    def up(self) -> bool:
        return self.writer is not None

    def send(self, xml: str) -> bool:
        w = self.writer
        if w is None:
            return False
        if w.transport.get_write_buffer_size() > MAX_BUFFER:
            log.warning("%s: the server is not reading, reconnecting", self.name)
            w.transport.abort()
            return False
        w.write(xml.encode("utf-8"))
        return True

    def send_ppli(self, xml: str):
        self.ppli = (time.monotonic(), xml)
        if self.send(xml):
            self.registered = True

    async def run(self):
        c, delay = self.link.cfg, 1.0
        while not self.closed:
            try:
                reader, writer = await asyncio.wait_for(asyncio.open_connection(
                    c["host"], int(c.get("port", 8089)), ssl=self.link.ssl,
                    server_hostname=str(c.get("server_name") or "") or c["host"]), 10)
            except (OSError, asyncio.TimeoutError) as e:
                log.warning("%s: cannot connect to the TAK Server: %s", self.name, e or "timed out")
            else:
                delay = 1.0
                log.info("%s: connected to the TAK Server", self.name)
                self.writer, self.registered, self.heard = writer, False, 0.0
                if self.ppli[1] and time.monotonic() - self.ppli[0] < PPLI_FRESH_S:
                    self.send_ppli(self.ppli[1])
                pinger = asyncio.ensure_future(self.keepalive())
                try:
                    await self.read(reader)
                except (OSError, asyncio.TimeoutError) as e:
                    log.warning("%s: TAK Server connection lost: %s", self.name, e or "silent too long")
                finally:
                    pinger.cancel()
                    self.writer, self.registered, self.heard = None, False, 0.0
                    writer.close()
            await asyncio.sleep(delay)
            delay = min(delay * 2, float(c.get("reconnect_max_s", 30)))

    async def keepalive(self):
        while True:
            self.send(ping(f"DCS-HUB-{self.unit or 'listener'}"))
            await asyncio.sleep(float(self.link.cfg.get("ping_s", 15)))

    async def read(self, reader: asyncio.StreamReader):
        buf = ""
        idle = float(self.link.cfg.get("idle_timeout_s", 60)) or None
        while not self.closed:      # before 3.12, wait_for can swallow a cancel
            data = await asyncio.wait_for(reader.read(65536), idle)
            if not data:
                log.info("%s: the TAK Server closed the connection", self.name)
                return
            buf += data.decode("utf-8", "replace")
            if len(buf) > MAX_BUFFER:
                log.warning("%s: oversized data from the TAK Server", self.name)
                return
            events, buf = self.link.split(buf)
            for xml in events:
                if len(xml) <= MAX_EVENT:
                    try:
                        self.link.received(self, xml)
                    except Exception:
                        log.exception("%s: bad event", self.name)

    def close(self):
        self.closed = True
        self.task.cancel()      # run()'s finally closes the stream, after what is queued


class TakServerLink:
    def __init__(self, hub: Any, cfg: dict, coalition: Optional[int],
                 parse: Callable, split: Callable, uid_of: Callable):
        self.ssl = make_context(cfg)         # raises on a bad config
        self.hub, self.cfg, self.coalition = hub, cfg, coalition
        self.parse, self.split, self.uid_of = parse, split, uid_of
        self.jets: dict[str, Connection] = {}
        self.waiting: dict[tuple, dict] = {}     # (uid, time) -> a 9-line being gathered
        self.done: dict[tuple, float] = {}
        self.listener = Connection(self, None)
        self.ticker = asyncio.ensure_future(self.run_tick())

    # ---------------------------------------------------------- jets
    def _wanted(self) -> dict:
        """CoT uid -> slot, for the jets that belong on the server."""
        return {self.uid_of(s.unit): s for s in self.hub.slots.values()
                if s.client and self.coalition in (None, s.side)}

    def jet_cot(self, xml: str, side: Optional[int]):
        """A jet's own PPLI or SPI (Hub.cot_broadcast)."""
        ev = self.parse(xml)
        if not ev:
            return
        uid = ev["uid"]
        spi = uid.endswith(".SPI")
        s = self._wanted().get(uid[:-4] if spi else uid)
        if not s:
            return
        conn = self.jets.get(s.unit)
        if spi:
            # never first: the server would take the SPI as this stream's contact
            if conn and conn.registered:
                conn.send(xml)
            return
        if not conn:
            conn = self.jets[s.unit] = Connection(self, s.unit)
        conn.send_ppli(xml)

    def jet_gone(self, unit: str, deletes: list):
        """The pilot left this unit: take it off the server's maps, then hang up."""
        conn = self.jets.pop(unit, None)
        if not conn:
            return
        if conn.registered:
            for xml in deletes:
                conn.send(xml)
        conn.close()

    async def run_tick(self):
        while True:
            await asyncio.sleep(1)
            self.tick()

    def tick(self):
        units = {s.unit for s in self._wanted().values()}
        for unit in list(self.jets):
            if unit not in units:
                self.jets.pop(unit).close()
        now = time.monotonic()
        self.done = {k: t for k, t in self.done.items() if now - t < REPEAT_S}

    # ---------------------------------------------------------- in
    def received(self, conn: Connection, xml: str):
        ev = self.parse(xml)
        if not ev or ev["type"].startswith("t-x"):      # pings, protocol offers
            return
        uid = ev["uid"]
        if uid.startswith("DCS-"):                      # our own jets, via the server
            if conn is self.listener and any(uid == self.uid_of(u) for u in self.jets):
                conn.heard = time.monotonic()
            return
        cache = self.hub.cot_cache
        cache[uid] = ev
        if len(cache) > MAX_CACHE:
            cache.pop(next(iter(cache)))
        if ev["nineline"] is None:
            return
        key = (uid, ev["root"].get("time", ""))
        if key in self.done:
            return
        w = self.waiting.get(key)
        if not w:
            if len(self.waiting) >= MAX_WAITING:
                return
            w = self.waiting[key] = {"ev": ev, "units": [], "everyone": False}
            w["timer"] = asyncio.get_running_loop().call_later(COLLECT_S, self.route, key)
        if conn is self.listener:
            w["everyone"] = True
        elif conn.unit not in w["units"]:
            w["units"].append(conn.unit)

    def route(self, key: tuple):
        w = self.waiting.pop(key, None)
        if not w:
            return
        now = time.monotonic()
        self.done[key] = now
        ev = w["ev"]
        sender = Sender(*sender_of(ev, self.hub.cot_cache), self.coalition)
        if not w["everyone"] and not (self.listener.up and self.listener.heard
                                      and now - self.listener.heard < HEARD_S):
            log.warning("9-line %s not tasked: the listener connection is not hearing the server's broadcasts, "
                        "so whom it was sent to is unknown", ev["uid"][:64])
            for unit in w["units"]:
                uid = self.uid_of(unit)
                for dest in sender.uids:
                    self.chat(unit, dest, self.hub.tak_chat(uid, unit, dest, sender.callsign,
                              f"{unit}: 9-line NOT TASKED, the hub's TAK Server link is not ready. Send it again."))
            return
        ev["dests"] = [] if w["everyone"] else [{"uid": self.uid_of(u), "callsign": ""} for u in w["units"]]
        self.hub.cot_nineline(sender, ev)

    # ---------------------------------------------------------- out
    def chat(self, unit: str, dest_uid: str, xml: str):
        """A GeoChat to one EUD: on the jet's stream, else the listener's."""
        if dest_uid:        # by uid: a callsign is not always known or unique
            xml = re.sub(r"<marti>.*?</marti>", lambda _m: f"<marti><dest uid={quoteattr(dest_uid)}/></marti>", xml)
        conn = self.jets.get(unit)
        if not (conn and conn.registered and conn.send(xml)):
            if not self.listener.send(xml):
                log.warning("reply for %s lost: no TAK Server connection", unit)

    def status(self) -> dict:
        return {"listener": self.listener.up, "hearing": bool(self.listener.heard
                and time.monotonic() - self.listener.heard < HEARD_S),
                "jets": [{"unit": u, "connected": c.up} for u, c in self.jets.items()]}

    async def stop(self):
        self.ticker.cancel()
        for w in self.waiting.values():
            w["timer"].cancel()
        conns = [self.listener, *self.jets.values()]
        for c in conns:
            c.close()
        await asyncio.gather(self.ticker, *(c.task for c in conns), return_exceptions=True)
