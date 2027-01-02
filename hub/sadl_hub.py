#!/usr/bin/env python3
"""DCS Data Gateway hub: WAN transport for DCS Data Gateway.

Runs next to the DCS dedicated server (or on a VPS). Pilots' client mods dial
OUT to the hub over one TLS WebSocket, so no player opens a port or needs a
VPN. Every JTAC input points at the hub, and the hub routes each tasking to the
one jet it is addressed to:

  * cas_request / dl_message JSON on UDP (ArmaTAK, the CA composer's UDP path,
    tests/fake_bridge.py), replies to the sender's host on reply_port, exactly
    like a single client's gateway on 17200/17201, or to the port it sent from
    when the message says "reply_to": "source" (JTACs behind a home router).
  * CoT over a TAK-style TCP stream (ATAK / WinTAK connect to the hub as their
    "server"): 9-lines addressed to a jet's contact go to that jet; the jets'
    PPLI and SPI come back as CoT; WILCO/CANTCO go to the tasking JTAC as a
    GeoChat direct message.

The DCS server's GameGUI hook (lua/armatak_hub_server_hook.lua) reports the
roster on a localhost control port and receives the one-time pairing lines the
hub mints for each player in a slot; it sends them to the player with
net.send_chat_to. A client proves its slot with that code.

Python 3.11+, standard library only. See docs/hub.md.
"""
from __future__ import annotations

import argparse
import asyncio
import base64
import datetime as dt
import hashlib
import ipaddress
import json
import logging
import logging.handlers
import math
import os
import queue
import re
import secrets
import socket
import ssl
import struct
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
from dataclasses import dataclass, field
from typing import Any, Callable, Optional

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import placement as PL  # noqa: E402

try:
    import tomllib
except ImportError:  # pragma: no cover
    tomllib = None

VERSION = "0.9.1"
PAIR_PREFIX = "~SH1|"
WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
MAX_WS_FRAME = 64 * 1024
MAX_JSON = 16 * 1024
MAX_COT = 64 * 1024
MAX_JSON_DEPTH = 32
# A peer that stops reading is dropped once this much is queued for it, so a
# stalled tablet or client cannot make the hub hold data without bound.
MAX_WRITE_BUFFER = 1024 * 1024
MAX_PENDING = 2000
MAX_UNASSIGNED = 200
MAX_UDP_SUBS = 256
# Jet roster: entries per datagram are kept under this many bytes (home routers
# often drop IP fragments), and a position older than this is left out.
ROSTER_JETS_BYTES = 1100
ROSTER_POS_MAX_AGE_S = 10
MAX_VIDEO_URL = 512
SIDE_NAMES = {0: "neutral", 1: "red", 2: "blue"}
MAX_HOOK_LINE = 512 * 1024
MIN_REMOTE_TOKEN = 16       # a DCS server on another machine logs in with the admin token
COALITIONS = {"red": 1, "blue": 2, "neutral": 0}

log = logging.getLogger("sadl-hub")

LAN_ALLOW = ["127.0.0.0/8", "::1/128", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "fc00::/7"]

DEFAULTS: dict[str, Any] = {
    "hub": {
        # What clients are told to dial (sent in the pairing line). Host must
        # be reachable from players' PCs; path is ignored by the hub.
        "public_url": "wss://127.0.0.1:17300/sadl",
        "admin_token": "",          # shared with the server hook; required
        "log_dir": "logs",
        "log_keep_days": 14,
        "pair_resend_s": 30,        # re-send a pairing line until the client links; the wait doubles each time, to 10 min
        "client_timeout_s": 45,     # close a client that sent nothing for this long
        # N3: the /status page takes the token from an "Authorization: Bearer"
        # or "X-Admin-Token" header. true also accepts ?token= in the URL
        # (it ends up in browser history and proxy logs).
        "status_token_in_url": False,
    },
    "clients": {"host": "0.0.0.0", "port": 17300, "tls": True,
                "cert": "hub-cert.pem", "key": "hub-key.pem",
                # connections open at once on the client port, per address and
                # in all (players behind one router share an address)
                "max_conns_per_addr": 16, "max_conns": 256},
    # The DCS server's hook. Same machine: plain TCP on host:port. Another
    # machine: `remote` lets it log in on the pilots' TLS port instead.
    "server_hook": {"host": "127.0.0.1", "port": 17302, "remote": False},
    # N2: the JTAC inputs accept only loopback and private LAN addresses unless
    # `allow` says otherwise. "any" in the list accepts anyone; an empty list
    # accepts no one.
    "jtac_udp": {"enabled": True, "host": "0.0.0.0", "port": 17200, "reply_port": 17201,
                 "coalition": "blue", "allow": LAN_ALLOW, "spi_subscribe_s": 600,
                 # frame of this input's positions when a message does not say
                 "frame": "arma",
                 # the jet roster, to senders that ask (keepalive "roster": true):
                 # repeated this often, until this long after the last ask
                 "roster_interval_s": 3, "roster_subscribe_s": 90},
    "cot_tcp": {"enabled": True, "host": "0.0.0.0", "port": 8087, "coalition": "blue",
                "allow": LAN_ALLOW, "relay_between_euds": True, "chat_sender_type": "a-f-A-M-F-A",
                # "arma" when the EUDs' map is fed by ArmaTAK, "wgs84" when it
                # is the DCS theatre
                "frame": "wgs84",
                # N3: at most this many EUD connections per address, and in all
                "max_conns_per_addr": 4, "max_conns": 64,
                # close an EUD connection that sent nothing for this long
                # (0 = never); ATAK and WinTAK send their position and pings
                "idle_timeout_s": 300,
                # TLS on the EUD port with the hub's certificate (clients.cert/key
                # unless cert/key are set here). ATAK/WinTAK then need the hub's
                # certificate in their truststore.
                "tls": False, "cert": "", "key": "",
                # PEM of the CA that signed the EUDs' client certificates. Set:
                # a EUD without such a certificate is refused (needs tls = true).
                # `--eud-certs` writes all of these files.
                "client_ca": ""},
    # Where the Arma terrain sits on the DCS theatre: the mission's
    # SRS_A3_Map.hpp (`file`), or `world`, `mode`, `shift`. Empty: not applied.
    "placement": {"file": "", "world": "", "mode": 0, "shift": []},
    # TAK Server: the hub connects out to it with a client certificate
    # (hub/tak_server.py). Off until enabled.
    "tak_server": {"enabled": False, "host": "", "port": 8089, "coalition": "blue",
                   "cert": "", "key": "", "key_password": "", "ca": "",
                   "server_name": "", "check_hostname": True,
                   "ping_s": 15, "idle_timeout_s": 60, "reconnect_max_s": 30},
    # TGP video: the hub asks a CloudTAK server for a video lease when a pilot
    # presses START STREAM and sends that pilot only the stream address. The
    # token stays here. Off until cloudtak_url and cloudtak_token are set.
    "video": {"cloudtak_url": "", "cloudtak_token": "",
              "hours": 24,                    # CloudTAK allows a normal user up to 24
              "name": "DCS TGP {player}",     # {player}; {callsign} {unit} are the jet at the first request
              "secure": False, "channel": "", "share": False, "publish": False, "recording": False,
              "source_type": "fixedwing",
              "renew_min": 60,                # a kept lease with less than this left is replaced
              "media_host": "",               # the MediaMTX host, when it is not the CloudTAK host
              "srt_port": 8890, "rtsp_port": 8554,
              "timeout_s": 20, "rate_per_10s": 3,
              "file": ""},                    # kept leases (default <log_dir>/video-leases.json)
    "routing": {"pending_ttl_s": 900, "unassigned_ttl_s": 600, "fallback": "f10",
                "rate_per_10s": 6,
                # a 9-line whose received_ms (the sender's clock) is this far
                # behind the hub's is refused (0 = never)
                "max_skew_s": 3600,
                # the same 9-line for the same jet within this long (several
                # ArmaTAK clients forwarding it) is delivered once (0 = off)
                "repeat_s": 30},
}


def merge(base: dict, over: dict) -> dict:
    out = {k: (dict(v) if isinstance(v, dict) else v) for k, v in base.items()}
    for k, v in (over or {}).items():
        if isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k] = merge(out[k], v)
        else:
            out[k] = v
    return out


def load_config(path: Optional[str]) -> dict:
    over = {}
    if path:
        if tomllib is None:
            raise SystemExit("Python 3.11+ is needed to read the TOML config")
        with open(path, "rb") as f:
            over = tomllib.load(f)
    cfg = merge(DEFAULTS, over)
    cfg["placement"]["base_dir"] = os.path.dirname(os.path.abspath(path)) if path else ""
    return cfg


# ------------------------------------------------------------------ helpers
def cert_pin(cert_pem_path: str) -> str:
    """base64url (no padding) SHA-256 of the certificate's DER, as clients pin it."""
    with open(cert_pem_path, "r", encoding="ascii") as f:
        der = ssl.PEM_cert_to_DER_cert(f.read())
    return base64.urlsafe_b64encode(hashlib.sha256(der).digest()).rstrip(b"=").decode()


def gen_cert(cert: str, key: str, cn: str) -> None:
    """Self-signed cert for the hub. Clients pin its fingerprint, so no CA is needed."""
    import subprocess
    subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
                    "-nodes", "-keyout", key, "-out", cert, "-days", "3650", "-subj", f"/CN={cn}"],
                   check=True, capture_output=True)
    try:
        os.chmod(key, 0o600)        # the private key is for the hub's user only
    except OSError:
        pass


EUD_P12_PASSWORD = "atakatak"     # TAK's usual data-package password
TABTAK_P12_PASSWORD = "tabtak"    # fixed by TABTAK for tabtak-tak.p12


def _openssl(*args: str) -> None:
    import subprocess
    r = subprocess.run(["openssl", *args], capture_output=True, text=True)
    if r.returncode:
        raise SystemExit(f"openssl {args[0]} failed: {r.stderr.strip()[-500:]}")


def _private(path: str) -> None:
    try:
        os.chmod(path, 0o600)
    except OSError:
        pass


def _signed_cert(out: str, name: str, cn: str, ext: str, ca: str, ca_key: str) -> tuple[str, str]:
    """An RSA certificate signed by the EUD CA. RSA because TABTAK and ATAK
    take it everywhere; elliptic-curve client keys do not."""
    cert, key = os.path.join(out, name + ".pem"), os.path.join(out, name + ".key")
    csr, extf = os.path.join(out, name + ".csr"), os.path.join(out, name + ".ext")
    _openssl("req", "-new", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", csr, "-subj", f"/CN={cn}")
    _private(key)
    with open(extf, "w", encoding="ascii") as f:
        f.write("basicConstraints=CA:FALSE\nkeyUsage=digitalSignature,keyEncipherment\n" + ext + "\n")
    _openssl("x509", "-req", "-in", csr, "-CA", ca, "-CAkey", ca_key, "-set_serial",
             str(secrets.randbits(63)), "-sha256", "-days", "825", "-extfile", extf, "-out", cert)
    os.remove(csr)
    os.remove(extf)
    return cert, key


def _p12(out: str, password: str, ca: str, cert: str = "", key: str = "", name: str = "") -> None:
    """PKCS#12 with 3DES/SHA-1, which Android (ATAK) and .NET Framework
    (TABTAK, WinTAK) both read; OpenSSL 3's default is too new for some."""
    args = ["pkcs12", "-export", "-out", out, "-passout", "pass:" + password,
            "-certpbe", "PBE-SHA1-3DES", "-macalg", "sha1"]
    if cert:
        args += ["-inkey", key, "-in", cert, "-certfile", ca, "-name", name, "-keypbe", "PBE-SHA1-3DES"]
    else:
        args += ["-nokeys", "-in", ca, "-caname", "eud-ca"]
    _openssl(*args)
    _private(out)


def gen_eud_certs(out: str, host: str, names: list, port: int, role: str = "west") -> dict:
    """Certificates for TLS on the EUD port. Keeps the CA and server
    certificate already in `out`, so adding a JTAC later changes nothing for
    the others. Each name gets a folder to hand to that JTAC."""
    os.makedirs(out, exist_ok=True)
    ca, ca_key = os.path.join(out, "eud-ca.pem"), os.path.join(out, "eud-ca.key")
    if not (os.path.exists(ca) and os.path.exists(ca_key)):
        _openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", ca_key, "-out", ca,
                 "-days", "3650", "-subj", "/CN=DCS Data Gateway hub CA",
                 "-addext", "keyUsage=critical,keyCertSign,cRLSign")
        _private(ca_key)
        for f in ("eud-server.pem", "eud-server.key"):     # signed by the old CA
            if os.path.exists(os.path.join(out, f)):
                os.remove(os.path.join(out, f))
    server, server_key = os.path.join(out, "eud-server.pem"), os.path.join(out, "eud-server.key")
    if not (os.path.exists(server) and os.path.exists(server_key)):
        try:
            san = "IP:" + str(ipaddress.ip_address(host))
        except ValueError:
            san = "DNS:" + host
        _signed_cert(out, "eud-server", host, f"extendedKeyUsage=serverAuth\nsubjectAltName={san}", ca, ca_key)
    truststore = os.path.join(out, "truststore.p12")
    _p12(truststore, EUD_P12_PASSWORD, ca)
    for name in names:
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]{0,39}", name):
            raise SystemExit(f"EUD name {name!r}: letters, digits, - and _ only (40 at most)")
        d = os.path.join(out, name)
        os.makedirs(d, exist_ok=True)
        cert, key = _signed_cert(d, name, name, "extendedKeyUsage=clientAuth", ca, ca_key)
        _p12(os.path.join(d, name + ".p12"), EUD_P12_PASSWORD, ca, cert, key, name)      # ATAK, WinTAK
        _p12(os.path.join(d, "truststore.p12"), EUD_P12_PASSWORD, ca)
        _p12(os.path.join(d, "tabtak-tak.p12"), TABTAK_P12_PASSWORD, ca, cert, key, name)
        with open(ca, "rb") as src, open(os.path.join(d, "tabtak-tak-ca.cer"), "wb") as dst:
            dst.write(src.read())
        with open(os.path.join(d, "tabtak-tak.txt"), "w", encoding="ascii") as f:
            f.write(f"host={host}\nstream_port={port}\nrole={role}\n")
        os.remove(cert)
        os.remove(key)          # it lives in the .p12 files only
    return {"cert": server, "key": server_key, "client_ca": ca}


def now_iso(t: Optional[float] = None) -> str:
    t = time.time() if t is None else t
    return dt.datetime.fromtimestamp(t, dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"


def now_ms() -> int:
    """The hub's clock, sent to clients so only it matters for a 9-line's age."""
    return int(time.time() * 1000)


def cot_uid(unit: str) -> str:
    """Same as lua/armatak_cot_out.lua M.uid: the CoT uid of a jet's PPLI."""
    return "DCS-" + re.sub(r"[^\w\-.]", "_", unit or "UNKNOWN", flags=re.ASCII)


def norm(s: Any) -> str:
    return re.sub(r"[\s\-_]", "", str(s or "")).upper()


def coalition_id(v: Any) -> Optional[int]:
    if v in (None, "", "any"):
        return None
    if isinstance(v, int):
        return v
    return COALITIONS.get(str(v).lower())


def addr_allowed(host: str, allow: list) -> bool:
    """N2: True when `host` is in `allow`. "any" allows everyone; an empty
    list allows no one (it used to mean anyone)."""
    allow = allow or []
    if any(str(a).lower() == "any" for a in allow):
        return True
    try:
        ip = ipaddress.ip_address(host)
    except ValueError:
        return False
    if ip.version == 6 and ip.ipv4_mapped:
        ip = ip.ipv4_mapped
    for a in allow:
        try:
            if ip in ipaddress.ip_network(a, strict=False):
                return True
        except ValueError:
            continue
    return False


def is_open(allow: list) -> bool:
    return any(str(a).lower() == "any" for a in (allow or []))


def load_json(data) -> Any:
    """json.loads that returns None for anything unusable: bad JSON, bad
    UTF-8, or nesting deeper than MAX_JSON_DEPTH (which would otherwise raise
    RecursionError here or later, when the message is walked)."""
    try:
        msg = json.loads(data)
    except (ValueError, RecursionError):
        return None
    stack = [(msg, 1)]
    while stack:
        v, depth = stack.pop()
        if isinstance(v, (dict, list)):
            if depth > MAX_JSON_DEPTH:
                return None
            stack.extend((x, depth + 1) for x in (v.values() if isinstance(v, dict) else v))
    return msg


def too_much_queued(writer) -> bool:
    """True when the peer is not reading what the hub sends it."""
    try:
        return writer.transport.get_write_buffer_size() > MAX_WRITE_BUFFER
    except Exception:
        return False


def drop_now(writer) -> None:
    try:
        writer.transport.abort()
    except Exception:
        pass


class RateLimit:
    def __init__(self, per_10s: int):
        self.per = per_10s
        self.hits: dict[str, list[float]] = {}

    def ok(self, key: str, now: float) -> bool:
        if self.per <= 0:
            return True
        h = [t for t in self.hits.get(key, []) if now - t < 10]
        if len(h) >= self.per:
            self.hits[key] = h
            return False
        h.append(now)
        self.hits[key] = h
        if len(self.hits) > 1024:       # forget senders that went quiet
            self.hits = {k: v for k, v in self.hits.items() if v and now - v[-1] < 10}
        return True


class EventLog:
    """JSON-lines event records (one file per UTC day) beside the text log."""

    def __init__(self, folder: str, keep_days: int):
        self.folder, self.keep = folder, keep_days
        self.day, self.f = None, None
        if folder:
            os.makedirs(folder, exist_ok=True)

    def write(self, stage: str, **kw):
        if not self.folder:
            return
        day = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%d")
        if day != self.day:
            if self.f:
                self.f.close()
            self.day = day
            self.f = open(os.path.join(self.folder, f"sadl-hub-{day}.jsonl"), "a", encoding="utf-8")
            self._prune()
        rec = {"t": now_iso(), "stage": stage}
        rec.update(kw)
        try:
            self.f.write(json.dumps(rec, separators=(",", ":")) + "\n")
            self.f.flush()
        except ValueError:      # closed at shutdown
            pass

    def _prune(self):
        cutoff = time.time() - self.keep * 86400
        for n in os.listdir(self.folder):
            p = os.path.join(self.folder, n)
            if n.startswith("sadl-hub-") and os.path.getmtime(p) < cutoff:
                try:
                    os.remove(p)
                except OSError:
                    pass


# ------------------------------------------------------------------ websocket
class WsClosed(Exception):
    pass


async def ws_read_frame(reader: asyncio.StreamReader) -> tuple[int, bytes, bool]:
    h = await reader.readexactly(2)
    fin, op = h[0] & 0x80, h[0] & 0x0F
    masked, n = h[1] & 0x80, h[1] & 0x7F
    if n == 126:
        n = struct.unpack("!H", await reader.readexactly(2))[0]
    elif n == 127:
        n = struct.unpack("!Q", await reader.readexactly(8))[0]
    if n > MAX_WS_FRAME:
        raise WsClosed("frame too large")
    if not masked:
        raise WsClosed("client frame not masked")
    mask = await reader.readexactly(4)
    data = await reader.readexactly(n)
    if n:
        key = (mask * (n // 4 + 1))[:n]
        data = (int.from_bytes(data, "big") ^ int.from_bytes(key, "big")).to_bytes(n, "big")
    return op, data, bool(fin)


def ws_frame(op: int, data: bytes, mask: bool = False) -> bytes:
    n = len(data)
    head = bytes([0x80 | op])
    mbit = 0x80 if mask else 0
    if n < 126:
        head += bytes([mbit | n])
    elif n < 65536:
        head += bytes([mbit | 126]) + struct.pack("!H", n)
    else:
        head += bytes([mbit | 127]) + struct.pack("!Q", n)
    if not mask:
        return head + data
    m = secrets.token_bytes(4)
    return head + m + bytes(b ^ m[i & 3] for i, b in enumerate(data))


class WsConn:
    def __init__(self, reader, writer):
        self.r, self.w = reader, writer
        self.closed = False

    async def recv(self) -> str:
        """Next text message; answers pings; raises WsClosed."""
        parts, first_op = [], None
        while True:
            op, data, fin = await ws_read_frame(self.r)
            if op == 0x8:
                raise WsClosed("close")
            if op == 0x9:
                self._write(ws_frame(0xA, data))
                continue
            if op == 0xA:
                continue
            if op in (0x1, 0x2):
                first_op, parts = op, [data]
            elif op == 0x0 and first_op is not None:
                parts.append(data)
            else:
                raise WsClosed("bad opcode")
            if sum(len(p) for p in parts) > MAX_WS_FRAME:
                raise WsClosed("message too large")
            if fin:
                return b"".join(parts).decode("utf-8", "replace")

    def _write(self, b: bytes):
        if self.closed:
            return
        if too_much_queued(self.w):
            self.closed = True
            drop_now(self.w)
            return
        self.w.write(b)

    def send(self, text: str):
        self._write(ws_frame(0x1, text.encode("utf-8")))

    def close(self):
        if not self.closed:
            try:
                self.w.write(ws_frame(0x8, b"\x03\xe8"))
            except Exception:
                pass
            self.closed = True
            try:
                self.w.close()
            except Exception:
                pass


# ------------------------------------------------------------------ CoT
def cot_parse(xml: str) -> Optional[dict]:
    """A CoT event as a dict, or None. Keeps the raw XML."""
    if "<!DOCTYPE" in xml or "<!ENTITY" in xml:
        return None                  # CoT has no DTD; entity tricks are not relayed
    try:
        root = ET.fromstring(xml)
    except ET.ParseError:
        return None
    if root.tag != "event":
        return None
    pt = root.find("point")
    det = root.find("detail")
    contact = det.find("contact") if det is not None else None
    lat = _float(pt.get("lat", "0")) if pt is not None else 0.0
    lon = _float(pt.get("lon", "0")) if pt is not None else 0.0
    if lat is None or lon is None or not (-90 <= lat <= 90 and -180 <= lon <= 180):
        return None
    ev = {"uid": root.get("uid", ""), "type": root.get("type", ""), "xml": xml,
          "callsign": contact.get("callsign", "") if contact is not None else "",
          "lat": lat, "lon": lon,
          "nineline": None, "dests": [], "root": root}
    if det is not None:
        nl = det.find("nineline")
        if nl is not None:
            ev["nineline"] = dict(nl.attrib)
        for d in det.iter("dest"):
            ev["dests"].append({"uid": d.get("uid", ""), "callsign": d.get("callsign", "")})
    return ev


def split_cot_stream(buf: str) -> tuple[list[str], str]:
    """Complete <event>...</event> documents from a TAK stream buffer."""
    out = []
    while True:
        end = buf.find("</event>")
        if end < 0:
            break
        end += len("</event>")
        chunk = buf[:end]
        buf = buf[end:]
        start = chunk.find("<event")
        if start >= 0:
            out.append(chunk[start:])
    return out, buf


def xml_esc(s: Any) -> str:
    return (str(s).replace("&", "&amp;").replace('"', "&quot;").replace("<", "&lt;").replace(">", "&gt;"))


def geochat(sender_uid: str, sender_cs: str, dest_uid: str, dest_cs: str, text: str,
            sender_type: str = "a-f-A-M-F-A", t: Optional[float] = None) -> str:
    t = time.time() if t is None else t
    mid = secrets.token_hex(8)
    return ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            f'<event version="2.0" uid="GeoChat.{xml_esc(sender_uid)}.{xml_esc(dest_uid)}.{mid}" type="b-t-f" '
            f'how="h-g-i-g-o" time="{now_iso(t)}" start="{now_iso(t)}" stale="{now_iso(t + 86400)}">'
            '<point lat="0.0" lon="0.0" hae="9999999.0" ce="9999999.0" le="9999999.0"/><detail>'
            f'<__chat parent="RootContactGroup" groupOwner="false" messageId="{mid}" '
            f'chatroom="{xml_esc(dest_cs)}" id="{xml_esc(dest_uid)}" senderCallsign="{xml_esc(sender_cs)}">'
            f'<chatgrp uid0="{xml_esc(sender_uid)}" uid1="{xml_esc(dest_uid)}" id="{xml_esc(dest_uid)}"/></__chat>'
            f'<link uid="{xml_esc(sender_uid)}" type="{xml_esc(sender_type)}" relation="p-p"/>'
            f'<remarks source="BAO.F.ATAK.{xml_esc(sender_uid)}" to="{xml_esc(dest_uid)}" '
            f'time="{now_iso(t)}">{xml_esc(text)}</remarks>'
            f'<marti><dest callsign="{xml_esc(dest_cs)}"/></marti></detail></event>')


def cot_delete(uid: str, typ: str) -> str:
    """Tells a TAK client to take `uid` off its map now (as ArmaTAK's src/cot/delete.rs)."""
    t = time.time()
    return (f'<?xml version="1.0" encoding="UTF-8"?><event version="2.0" uid="{xml_esc(uid)}.delete" type="t-x-d-d" '
            f'how="m-g" time="{now_iso(t)}" start="{now_iso(t)}" stale="{now_iso(t + 60)}">'
            '<point lat="0.0" lon="0.0" hae="9999999.0" ce="9999999.0" le="9999999.0"/><detail>'
            f'<link uid="{xml_esc(uid)}" type="{xml_esc(typ)}" relation="none"/><__forcedelete/></detail></event>')


JET_STALE_S = 10.0          # a jet's report without a usable stale time
JET_STALE_MAX_S = 300.0


def restamp(xml: str, ev: dict) -> str:
    """A jet's event dated by the hub's clock: the pilot's PC clock may be
    wrong, and a TAK client hides what is already stale. How long the event
    lasts stays as the pilot's gateway set it."""
    start, stale = (parse_iso(ev["root"].get(k)) for k in ("start", "stale"))
    lasts = stale - start if start is not None and stale is not None else 0.0
    if not 0 < lasts <= JET_STALE_MAX_S:
        lasts = JET_STALE_S
    now = time.time()
    stamps = {"time": now_iso(now), "start": now_iso(now), "stale": now_iso(now + lasts)}
    tag = re.search(r"<event\b[^>]*>", xml)
    if not tag:
        return xml
    new = re.sub(r"""(\s)(time|start|stale)\s*=\s*("[^"]*"|'[^']*')""",
                 lambda m: f'{m[1]}{m[2]}="{stamps[m[2]]}"', tag[0])
    return xml[:tag.start()] + new + xml[tag.end():]


def with_stream_endpoint(xml: str) -> str:
    """Make a jet's contact routable through the hub: ATAK sends to a contact
    with endpoint *:-1:stcp through its server connection."""
    if "endpoint=" in xml:
        return xml
    return xml.replace("<contact ", '<contact endpoint="*:-1:stcp" ', 1)


def ppli_state(ev: dict) -> tuple[dict, str]:
    """(position fields, video URL) of a jet's own PPLI, for the roster."""
    root = ev["root"]
    pos = {"lat": ev["lat"], "lon": ev["lon"]}
    for key, path, attr in (("alt_m", "point", "hae"), ("heading_deg", "detail/track", "course"),
                            ("speed_mps", "detail/track", "speed")):
        el = root.find(path)
        v = _float(el.get(attr)) if el is not None else None
        if v is not None:
            pos[key] = v
    video = root.find("detail/__video")
    url = video.get("url", "") if video is not None else ""
    return pos, url if len(url) <= MAX_VIDEO_URL else ""


# ------------------------------------------------------------------ video leases
LEASE_PATH_RE = re.compile(r"^[A-Za-z0-9._-]{1,128}$")


def parse_iso(s: Any) -> Optional[float]:
    """CloudTAK's expiration ('2026-12-23T02:10:00.000Z', '2026-12-23 02:10:00+00') as Unix seconds."""
    if not isinstance(s, str):
        return None
    t = s.strip().replace(" ", "T", 1)
    if t.endswith(("Z", "z")):
        t = t[:-1] + "+00:00"
    m = re.search(r"([+-]\d\d)(\d\d)?$", t)
    if m and ":" not in t[m.start():]:
        t = t[:m.start()] + m.group(1) + ":" + (m.group(2) or "00")
    try:
        d = dt.datetime.fromisoformat(t)
    except ValueError:
        return None
    if d.tzinfo is None:
        d = d.replace(tzinfo=dt.timezone.utc)
    return d.timestamp()


def http_json(method: str, url: str, token: str, body: Optional[dict], timeout: float) -> tuple[int, Any]:
    """One JSON request with a Bearer token. -> (HTTP status, decoded body or None). Raises OSError."""
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", "Bearer " + token)
    req.add_header("Accept", "application/json")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            status, raw = r.status, r.read(MAX_COT)
    except urllib.error.HTTPError as e:
        status, raw = e.code, e.read(MAX_COT)
    try:
        return status, json.loads(raw.decode("utf-8"))
    except ValueError:
        return status, None


class VideoLeases:
    """CloudTAK video leases for the pilots' TGP streams, one per pilot (keyed
    by pilot_key), kept in a file so a pilot keeps one address for the lease's
    life: across jets, reconnects and hub restarts."""

    @staticmethod
    def pilot_key(ucid: str, name: str, unit: str) -> str:
        """The lease's owner: the pilot's DCS account (UCID). Without one, the
        player name in that jet, so two pilots never share a lease."""
        ucid = str(ucid or "").strip()
        if ucid:
            return "ucid:" + ucid
        return "anon:" + json.dumps([str(name or ""), str(unit or "")])

    def __init__(self, cfg: dict, log_dir: str, http: Callable = http_json):
        self.cfg = cfg
        self.http = http
        self.base = str(cfg.get("cloudtak_url") or "").strip().rstrip("/")
        self.token = str(cfg.get("cloudtak_token") or "").strip()
        u = urllib.parse.urlsplit(self.base)
        self.problem = ""
        if not self.base and not self.token:
            self.problem = "the hub has no CloudTAK server set ([video] in sadl-hub.toml)"
        elif u.scheme not in ("https", "http") or not u.hostname or u.path or u.query or u.username:
            self.problem = "video.cloudtak_url must look like https://map.example.com"
        elif not self.token or re.search(r"\s", self.token):
            self.problem = "video.cloudtak_token is not set"
        self.host = str(cfg.get("media_host") or "").strip() or (u.hostname or "")
        self.file = str(cfg.get("file") or "") or os.path.join(log_dir, "video-leases.json")
        self.leases: dict[str, dict] = {}
        self.busy: dict[str, asyncio.Future] = {}
        self.rate = RateLimit(int(cfg.get("rate_per_10s", 3)))
        self.granted = 0
        try:
            with open(self.file, "r", encoding="utf-8") as f:
                kept = json.load(f)
            if isinstance(kept, dict) and kept.get("server") == self.base and isinstance(kept.get("leases"), dict):
                # entries from before leases belonged to pilots were keyed by the
                # jet's unit name: those are not handed to anyone
                self.leases = {k: v for k, v in kept["leases"].items()
                               if isinstance(k, str) and k.startswith(("ucid:", "anon:"))
                               and isinstance(v, dict) and LEASE_PATH_RE.match(str(v.get("path", "")))}
        except (OSError, ValueError):
            pass

    @property
    def enabled(self) -> bool:
        return not self.problem

    def save(self):
        try:
            os.makedirs(os.path.dirname(self.file) or ".", exist_ok=True)
            tmp = self.file + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump({"server": self.base, "leases": self.leases}, f)
            os.replace(tmp, self.file)
        except OSError as e:
            log.warning("video: could not keep the leases in %s: %s", self.file, e)

    def fresh(self, lease: Optional[dict], now: float) -> bool:
        if not lease:
            return False
        exp = lease.get("expires")
        return exp is None or exp - now > float(self.cfg.get("renew_min", 60)) * 60

    def accept(self, r: Any) -> dict:
        if not isinstance(r, dict) or not LEASE_PATH_RE.match(str(r.get("path", ""))):
            raise ValueError("CloudTAK answered without a usable lease path")
        exp = r.get("expiration")
        expires = None
        if exp is not None:
            expires = parse_iso(exp)
            if expires is None:
                raise ValueError("CloudTAK answered with an unreadable expiration")

        def s(k):
            v = r.get(k)
            return v if isinstance(v, str) and v and not re.search(r'[\s"]', v) else None
        return {"id": r.get("id"), "path": r["path"], "expires": expires, "name": r.get("name"),
                "stream_user": s("stream_user"), "stream_pass": s("stream_pass"),
                "read_user": s("read_user"), "read_pass": s("read_pass")}

    def answer(self, lease: dict) -> dict:
        """What the pilot's client gets: the stream address, never the token."""
        mm = {"host": self.host, "path": lease["path"],
              "srt_port": int(self.cfg.get("srt_port", 8890)), "rtsp_port": int(self.cfg.get("rtsp_port", 8554))}
        for a, b in (("publish_user", "stream_user"), ("publish_pass", "stream_pass"),
                     ("read_user", "read_user"), ("read_pass", "read_pass")):
            if lease.get(b):
                mm[a] = lease[b]
        return {"type": "video_lease", "ok": True, "mediamtx": mm, "expires": lease.get("expires"),
                "name": lease.get("name")}

    def _fetch(self, key: str, name: str, now: float) -> dict:
        """Blocking (runs in a thread): the kept lease if CloudTAK still has it, else a new one."""
        timeout = float(self.cfg.get("timeout_s", 20))
        kept = self.leases.get(key)
        if self.fresh(kept, now):
            status, r = self.http("GET", f"{self.base}/api/video/lease/{kept['path']}", self.token, None, timeout)
            if status == 200:
                lease = self.accept(r)
                if self.fresh(lease, now):
                    return lease
            elif status in (401, 403):
                raise ValueError("CloudTAK refused the hub's API token")
        hours = float(self.cfg.get("hours", 24))
        body = {"name": name, "duration": max(60, int(round(hours * 3600))), "ephemeral": False, "permanent": False,
                "recording": bool(self.cfg.get("recording")), "publish": bool(self.cfg.get("publish")),
                "share": bool(self.cfg.get("share")), "secure": bool(self.cfg.get("secure")),
                "source_type": str(self.cfg.get("source_type") or "fixedwing"), "source_model": "DCS targeting pod"}
        if self.cfg.get("channel"):
            body["channel"] = str(self.cfg["channel"])
        status, r = self.http("POST", f"{self.base}/api/video/lease", self.token, body, timeout)
        if status in (401, 403):
            raise ValueError("CloudTAK refused the hub's API token")
        if status != 200:
            msg = r.get("message") if isinstance(r, dict) else None
            raise ValueError(str(msg or f"CloudTAK answered HTTP {status}")[:200])
        self.granted += 1
        return self.accept(r)

    async def lease(self, key: str, name: str, player: str = "") -> dict:
        """The answer for one pilot (key: pilot_key). Requests for the same pilot
        share one CloudTAK call. player: the name shown on the status page."""
        if not self.enabled:
            return {"type": "video_lease", "ok": False, "reason": self.problem}
        fut = self.busy.get(key)
        if fut is None:
            fut = asyncio.ensure_future(asyncio.to_thread(self._fetch, key, name, time.time()))
            self.busy[key] = fut
            fut.add_done_callback(lambda _f: self.busy.pop(key, None))
        try:
            lease = await asyncio.shield(fut)
        except ValueError as e:
            return {"type": "video_lease", "ok": False, "reason": str(e)}
        except OSError as e:
            return {"type": "video_lease", "ok": False,
                    "reason": f"the hub cannot reach CloudTAK ({str(getattr(e, 'reason', e))[:120]})"}
        lease["player"] = str(player or "")[:80]
        if self.leases.get(key) != lease:
            self.leases[key] = lease
            self.save()
        return self.answer(lease)


# ------------------------------------------------------------------ state
@dataclass
class Slot:
    player_id: int
    ucid: str
    name: str
    side: int
    slot: str
    unit: str
    callsign: str = ""
    group: str = ""
    group_id: Optional[int] = None
    unit_type: str = ""
    code: str = ""
    client: Optional["ClientSession"] = None
    last_pair: float = 0.0
    pair_tries: int = 0      # pairing lines re-sent since the slot was taken or last linked
    cot_callsign: str = ""   # callsign seen in the jet's own PPLI
    pos: dict = field(default_factory=dict)   # lat, lon, alt_m, heading_deg, speed_mps from that PPLI
    pos_t: float = 0.0       # time.monotonic() of it
    video_url: str = ""      # TGP stream the PPLI advertises
    cot_types: dict = field(default_factory=dict)   # CoT uid -> type of what the jet has sent: PPLI, SPI

    def key(self):
        return (self.player_id, self.ucid, self.slot, self.unit)


@dataclass
class Pending:
    ref: str
    unit: str
    source: dict           # {'kind':'udp','host','port'} | {'kind':'cot','conn','uid','callsign'}
    msg_id: str
    kind: str
    t: float
    answered: bool = False
    others: list = field(default_factory=list)   # further senders of the same 9-line
    content: str = ""                            # what a repeat must match
    session: Any = None                          # the client it was delivered to
    status: Optional[dict] = None                # last cas_status / cas_response,
    response: Optional[dict] = None              # replayed to a late sender


@dataclass
class Unassigned:
    ref: str
    t: float
    source: dict
    why: str
    summary: str


class ClientSession:
    def __init__(self, hub: "Hub", ws: WsConn, peer: str):
        self.hub, self.ws, self.peer = hub, ws, peer
        self.slot: Optional[Slot] = None
        self.last_rx = time.monotonic()
        self.info: dict = {}

    def send(self, obj: dict):
        self.ws.send(json.dumps(obj, separators=(",", ":")))


class TcpHook:
    """The DCS server's hook on this machine: JSON lines over TCP."""

    def __init__(self, writer: asyncio.StreamWriter):
        self.w = writer

    def send(self, obj: dict) -> bool:
        if too_much_queued(self.w):
            drop_now(self.w)
            return False
        try:
            self.w.write((json.dumps(obj, separators=(",", ":")) + "\n").encode())
            return True
        except Exception:
            return False

    def close(self):
        self.w.close()


class WsHook:
    """The hook of a DCS server on another machine: the pilots' WebSocket over TLS."""

    def __init__(self, ws: WsConn):
        self.ws = ws

    def send(self, obj: dict) -> bool:
        self.ws.send(json.dumps(obj, separators=(",", ":")))
        return not self.ws.closed

    def close(self):
        self.ws.close()


class CotConn:
    def __init__(self, hub: "Hub", reader, writer, peer: str, coalition: Optional[int]):
        self.hub, self.r, self.w, self.peer, self.coalition = hub, reader, writer, peer, coalition
        self.uids: set[str] = set()      # EUD uids seen on this connection
        self.callsign = ""
        self.dead = False                # dropped for not reading; nothing more is queued

    def send(self, xml: str):
        if self.dead:
            return
        if too_much_queued(self.w):
            log.warning("EUD %s is not reading: dropped", self.peer)
            self.dead = True
            drop_now(self.w)
            return
        try:
            self.w.write(xml.encode("utf-8"))
        except Exception:
            pass


def peer_cn(writer) -> str:
    """Common name of the EUD's client certificate ("" without one)."""
    cert = writer.get_extra_info("peercert") or {}
    for rdn in cert.get("subject", ()):
        for k, v in rdn:
            if k == "commonName":
                return str(v)
    return ""


# ------------------------------------------------------------------ hub
class Hub:
    def __init__(self, cfg: dict, pin: str = ""):
        self.cfg = cfg
        self.pin = pin
        place = cfg.get("placement") or {}
        self.placement = PL.load(place, place.get("base_dir", ""))
        for name in ("jtac_udp", "cot_tcp"):
            if cfg[name].get("frame") not in ("arma", "wgs84"):
                raise ValueError(f'{name}.frame must be "arma" or "wgs84"')
        if cfg["server_hook"].get("remote") and not cfg["clients"]["tls"]:
            raise ValueError("server_hook.remote needs clients.tls = true: it carries the admin token")
        self.udp_wgs84: set[tuple] = set()        # UDP senders that said their positions are the theatre's
        self.slots: dict[int, Slot] = {}          # player id -> slot
        self.by_code: dict[str, Slot] = {}
        self.pending: dict[str, Pending] = {}
        self.unassigned: list[Unassigned] = []
        self.cot_conns: list[CotConn] = []
        self.tak = None                           # TakServerLink when [tak_server] is enabled
        self.cot_cache: dict[str, dict] = {}      # uid -> last event (for IP / egress / friendly refs)
        self.server_hook: Optional[TcpHook | WsHook] = None     # the DCS server, once logged in
        self.udp: Optional[asyncio.DatagramTransport] = None
        self.udp_subs: dict[tuple, float] = {}    # (host, port) -> expiry, SPI subscribers
        self.roster_subs: dict[tuple, float] = {}  # (host, port) -> expiry, jet roster subscribers
        self.roster_seq = 0
        self.roster_due = 0.0                     # time.monotonic() of the next periodic roster
        self.roster_sent: list = []               # (unit, side, linked) of the last one sent
        self.client_conns: dict[str, int] = {}    # address -> open connections on the client port
        self.skew_seen: set[str] = set()          # senders whose clock difference was logged
        self.recent: dict[tuple, Pending] = {}    # (unit, 9-line id) -> tasking just sent
        self.rate = RateLimit(int(cfg["routing"]["rate_per_10s"]))
        self.events = EventLog(cfg["hub"]["log_dir"], int(cfg["hub"]["log_keep_days"]))
        self.servers: list = []
        self.video = VideoLeases(cfg.get("video") or {}, cfg["hub"]["log_dir"])
        self.tasks: set = set()
        self.stats = {"tasked": 0, "delivered": 0, "unassigned": 0, "fallback": 0, "rejected_inputs": 0}
        self.refused_at: dict[str, tuple[float, int]] = {}   # input -> (when a refusal was last logged, refused since)

    # ---------------------------------------------------------- map placement
    def pos_out(self, lat: float, lon: float, frame: str) -> tuple[float, float, str]:
        """A theatre (DCS) position for a consumer of `frame` ("arma" or
        "wgs84"): (lat, lon, coord_frame). Every position the hub sends to a
        JTAC goes through here."""
        if frame == "arma" and self.placement:
            lat, lon = self.placement.to_arma(lat, lon)
            return lat, lon, self.placement.frame
        return lat, lon, "wgs84"

    def jet_cot(self, xml: str, frame: str) -> str:
        """A jet's PPLI / SPI event for a consumer of `frame`."""
        if frame != "arma" or not self.placement:
            return xml
        xml = self.placement.shift_cot(xml, to_dcs=False)
        mark = f'<_armatak coord_frame="{self.placement.frame}"/>'
        return xml.replace("</detail>", mark + "</detail>", 1)

    def place_tasking(self, msg: dict, default_frame: str) -> tuple[dict, Optional[str]]:
        """A tasking with its positions on the theatre, and why not if it
        cannot be placed. Without a placement it goes on as it came (the
        client's map_coord applies)."""
        if not self.placement:
            return msg, None
        # a dl_message without a frame is the in-DCS composer's: theatre
        frame = msg.get("coord_frame") or (default_frame if msg.get("type") == "cas_request" else "wgs84")
        frame = str(frame)
        if frame != "arma" and not frame.startswith("arma:"):
            return msg, None
        why = self.placement.check_world(frame)
        if why:
            return msg, why

        def move(d):
            if not isinstance(d, dict):
                return d
            lat, lon = _float(d.get("lat")), _float(d.get("lon"))
            if lat is None or lon is None:
                return d
            lat, lon = self.placement.to_dcs(lat, lon)
            return dict(d, lat=lat, lon=lon)

        out = move(dict(msg, coord_frame="wgs84"))
        if isinstance(out.get("nineline"), dict):
            nl = out["nineline"]
            if _float(nl.get("lat")) is not None and _float(nl.get("lon")) is not None:
                # for the sender's own magnetic variation (lines 2 and 9)
                out["sender_pos"] = {"lat": _float(nl["lat"]), "lon": _float(nl["lon"])}
            out["nineline"] = move(nl)
        if isinstance(out.get("positions"), dict):
            out["positions"] = {k: move(v) for k, v in out["positions"].items()}
        return out, None

    # ---------------------------------------------------------- ids
    def new_ref(self) -> str:
        return "H" + secrets.token_hex(5)

    # ---------------------------------------------------------- server hook (roster + pairing)
    async def on_server_hook(self, reader, writer):
        """The hook over plain TCP, from this machine (or a LAN)."""
        peer = writer.get_extra_info("peername")
        if peer and not addr_allowed(peer[0], LAN_ALLOW):
            log.warning("server hook from %s refused: from the internet it must use the TLS link "
                        "(server_hook.remote, docs/hub.md)", peer)
            writer.close()
            return
        link = TcpHook(writer)
        log.info("server hook connected from %s", peer)
        try:
            while True:
                # the hello must come promptly; after it the hook sends rosters
                line = await asyncio.wait_for(reader.readline(), None if self.server_hook is link else 10)
                if not line:
                    break
                msg = load_json(line)
                if not isinstance(msg, dict):
                    continue
                if self.server_hook is not link:
                    if msg.get("type") != "hello" or not self.token_ok(msg.get("token")):
                        log.warning("server hook from %s: bad hello", peer)
                        break
                    self.server_hook_up(link, msg)
                    continue
                self.server_message(msg)
        except ValueError:
            log.warning("server hook from %s: line over %d bytes, closed", peer, MAX_HOOK_LINE)
        except (OSError, asyncio.IncompleteReadError, asyncio.TimeoutError):
            pass
        finally:
            self.server_hook_down(link)

    async def remote_server_hook(self, ws: "WsConn", hello: dict, peer: str):
        """The hook of a DCS server on another machine, on the pilots' TLS port."""
        link = WsHook(ws)
        why = self.remote_refused(hello)
        if why:
            log.warning("server hook from %s refused: %s", peer, why)
            link.send({"type": "error", "reason": why})
            return
        log.info("server hook connected from %s over TLS", peer)
        self.server_hook_up(link, hello)
        try:
            while self.server_hook is link:
                msg = load_json(await asyncio.wait_for(ws.recv(), float(self.cfg["hub"]["client_timeout_s"])))
                if isinstance(msg, dict) and self.server_hook is link:
                    self.server_message(msg)
        finally:
            self.server_hook_down(link)

    def remote_refused(self, hello: dict) -> str:
        tok = self.cfg["hub"]["admin_token"]
        if not self.cfg["server_hook"].get("remote"):
            return "server_hook.remote is off in sadl-hub.toml"
        if len(tok) < MIN_REMOTE_TOKEN or tok.startswith("change-me"):
            return f"the hub's admin_token must be your own, {MIN_REMOTE_TOKEN} characters or more"
        return "" if self.token_ok(hello.get("code")) else "wrong admin token"

    def token_ok(self, given: Any) -> bool:
        tok = self.cfg["hub"]["admin_token"]
        return bool(tok) and secrets.compare_digest(str(given or "").encode(), tok.encode())

    def server_hook_up(self, link: "TcpHook | WsHook", hello: dict):
        old, self.server_hook = self.server_hook, link
        if old:
            old.close()
        self._server_send({"type": "welcome", "version": 1, "hub": VERSION, "time_ms": now_ms()})
        log.info("server hook authenticated (%s)", hello.get("server", "?"))

    def server_hook_down(self, link: "TcpHook | WsHook"):
        if self.server_hook is link:
            self.server_hook = None
        link.close()
        log.info("server hook disconnected")

    def server_message(self, msg: dict):
        t = msg.get("type")
        if t == "roster":
            self.apply_roster(msg.get("players") or [], time.time())
        elif t == "ping":
            self._server_send({"type": "pong", "t": msg.get("t"), "time_ms": now_ms()})
        elif t == "fallback_result":
            self.events.write("fallback_result", ref=msg.get("ref"), ok=msg.get("ok"), err=msg.get("err"))

    def _server_send(self, obj: dict) -> bool:
        link = self.server_hook
        if not link:
            return False
        if not link.send(obj):
            log.warning("server hook is not reading: dropped")
            if self.server_hook is link:
                self.server_hook = None
            return False
        return True

    def pair_line(self, s: Slot) -> str:
        return f"{PAIR_PREFIX}{self.cfg['hub']['public_url']}|{self.pin}|{s.code}|{s.unit}"

    def apply_roster(self, players: list, now: float):
        seen = set()
        for p in players if isinstance(players, list) else []:
            try:
                pid = int(p["id"])
                side = int(p.get("side") or 0)
            except (KeyError, TypeError, ValueError, AttributeError):
                continue
            unit = str(p.get("unit") or "")
            if not unit:            # spectators, CA / JTAC seats without a unit
                continue
            seen.add(pid)
            new = Slot(player_id=pid, ucid=str(p.get("ucid", "")), name=str(p.get("name", "")),
                       side=side, slot=str(p.get("slot", "")), unit=unit,
                       callsign=str(p.get("callsign") or ""), group=str(p.get("group") or ""),
                       group_id=p.get("group_id"), unit_type=str(p.get("unit_type") or ""))
            old = self.slots.get(pid)
            if old and old.key() == new.key():
                old.callsign, old.group, old.group_id, old.unit_type, old.name = \
                    new.callsign, new.group, new.group_id, new.unit_type, new.name
                old.side = new.side
                continue
            if old:
                self.drop_slot(old, "pilot changed slot")
            new.code = secrets.token_urlsafe(12)
            self.slots[pid] = new
            self.by_code[new.code] = new
            log.info("roster: %s (%s) in %s [%s] side %d", new.name, pid, new.unit, new.unit_type, new.side)
            self.events.write("roster_join", player=pid, ucid=new.ucid, unit=new.unit, side=new.side)
            self.send_pair(new, now)
        for pid in list(self.slots):
            if pid not in seen:
                self.drop_slot(self.slots[pid], "pilot left slot")
        self.publish_roster_changes()

    def send_pair(self, s: Slot, now: float) -> bool:
        """-> False with no DCS server to carry the line. That is not counted
        as a line sent, so it goes out as soon as the server is back."""
        if not self._server_send({"type": "pair", "player_id": s.player_id, "unit": s.unit, "line": self.pair_line(s)}):
            return False
        s.last_pair = now
        return True

    def drop_slot(self, s: Slot, why: str):
        log.info("roster: %s left %s (%s)", s.name, s.unit, why)
        self.events.write("roster_leave", player=s.player_id, unit=s.unit, why=why)
        self.slots.pop(s.player_id, None)
        self.by_code.pop(s.code, None)
        if s.client:
            try:
                s.client.send({"type": "bye", "reason": why})
            except Exception:
                pass
            s.client.ws.close()
            s.client.slot = None
            s.client = None
        # Off the JTACs' maps now, not when it goes stale. The SPI first: it hangs on the jet.
        gone = [cot_delete(uid, typ) for uid, typ in sorted(s.cot_types.items(), reverse=True)]
        for xml in gone:
            self.cot_to_euds(xml, s.side)
        if self.tak:
            self.tak.jet_gone(s.unit, gone)
        for p in list(self.pending.values()):
            if p.unit == s.unit and not p.answered:
                self.reply_to_source(p, {"type": "cas_status", "status": "cancelled", "reason": why})
                self.pending.pop(p.ref, None)
        for key in [k for k in self.recent if k[0] == s.unit]:
            del self.recent[key]

    # ---------------------------------------------------------- lookup
    def find_slot(self, name: str) -> Optional[Slot]:
        if not name:
            return None
        for s in self.slots.values():
            if s.unit == name:
                return s
        n = norm(name)
        for s in self.slots.values():
            if n and n in (norm(s.unit), norm(s.callsign), norm(s.cot_callsign), norm(cot_uid(s.unit))):
                return s
        return None

    # ---------------------------------------------------------- clients (pilots' mods)
    async def on_client(self, reader, writer):
        peer = writer.get_extra_info("peername")
        peer_s = f"{peer[0]}:{peer[1]}" if peer else "?"
        ip = peer[0] if peer else "?"
        c = self.cfg["clients"]
        if (self.client_conns.get(ip, 0) >= int(c.get("max_conns_per_addr", 16))
                or sum(self.client_conns.values()) >= int(c.get("max_conns", 256))):
            self.stats["rejected_inputs"] += 1
            log.warning("client %s refused: connection limit", peer_s)
            writer.close()
            return
        self.client_conns[ip] = self.client_conns.get(ip, 0) + 1
        try:
            await self._client(reader, writer, peer_s)
        finally:
            n = self.client_conns.get(ip, 1) - 1
            if n > 0:
                self.client_conns[ip] = n
            else:
                self.client_conns.pop(ip, None)

    async def _client(self, reader, writer, peer_s: str):
        try:
            req = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), 10)
        except Exception:
            writer.close()
            return
        lines = req.decode("latin-1").split("\r\n")
        path = lines[0].split(" ")[1] if len(lines[0].split(" ")) > 1 else "/"
        headers = {}
        for l in lines[1:]:
            if ":" in l:
                k, v = l.split(":", 1)
                headers[k.strip().lower()] = v.strip()
        if headers.get("upgrade", "").lower() != "websocket":
            await self.http_status(writer, path, headers)
            return
        key = headers.get("sec-websocket-key", "")
        acc = base64.b64encode(hashlib.sha1((key + WS_GUID).encode()).digest()).decode()
        writer.write(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                      f"Sec-WebSocket-Accept: {acc}\r\n\r\n").encode())
        ws = WsConn(reader, writer)
        sess = ClientSession(self, ws, peer_s)
        try:
            first = await asyncio.wait_for(ws.recv(), 15)
            hello = load_json(first) if len(first) <= MAX_JSON else None
            if isinstance(hello, dict) and hello.get("type") == "hello" and hello.get("role") == "server":
                await self.remote_server_hook(ws, hello, peer_s)
                return
            if not self.client_hello(sess, first):
                return
            while True:
                text = await ws.recv()
                sess.last_rx = time.monotonic()
                if len(text) > MAX_JSON:
                    continue
                msg = load_json(text)
                if isinstance(msg, dict):
                    self.client_message(sess, msg)
        except (WsClosed, OSError, asyncio.IncompleteReadError, asyncio.TimeoutError):
            pass
        finally:
            s = sess.slot
            if s and s.client is sess:
                s.client = None
                self.publish_roster_changes()
                log.info("client %s for %s disconnected", peer_s, s.unit)
                self.events.write("client_down", unit=s.unit, peer=peer_s)
            ws.close()

    def client_hello(self, sess: ClientSession, text: str) -> bool:
        msg = load_json(text) if len(text) <= MAX_JSON else None
        if not isinstance(msg, dict):
            msg = {}
        s = self.by_code.get(str(msg.get("code", ""))) if msg.get("type") == "hello" else None
        if not s:
            sess.send({"type": "error", "reason": "unknown or expired pairing code"})
            log.info("client %s: refused (bad code)", sess.peer)
            sess.ws.close()
            return False
        if s.client and s.client is not sess:
            s.client.send({"type": "bye", "reason": "replaced by a new connection"})
            s.client.ws.close()
        s.client, sess.slot = sess, s
        s.pair_tries = 0     # if this link drops, the pairing line is prompt again
        sess.info = {k: msg.get(k) for k in ("mod", "dll", "dcs", "unit") if k in msg}
        if msg.get("unit") and msg.get("unit") != s.unit:
            log.warning("client for %s reports unit %s", s.unit, msg.get("unit"))
        sess.send({"type": "welcome", "version": 1, "hub": VERSION, "unit": s.unit, "side": s.side,
                   "cot_uid": cot_uid(s.unit), "video_lease": self.video.enabled, "time_ms": now_ms()})
        log.info("client %s linked: %s (%s) %s", sess.peer, s.unit, s.name, sess.info)
        self.events.write("client_up", unit=s.unit, peer=sess.peer, info=sess.info)
        self.publish_roster_changes()
        return True

    def client_message(self, sess: ClientSession, msg: dict):
        s = sess.slot
        if not s:
            return
        t = msg.get("type")
        if t == "ping":
            sess.send({"type": "pong", "t": msg.get("t"), "time_ms": now_ms()})
        elif t in ("cas_status", "cas_response", "dl_status"):
            p = self.pending.get(str(msg.get("ref", "")))
            if not p or p.unit != s.unit:
                return                       # a jet may only answer its own taskings
            out = {k: v for k, v in msg.items() if k != "ref"}
            out["id"] = p.msg_id
            out["dcs_unit"] = s.unit
            self.events.write("reply", ref=p.ref, unit=s.unit, type=t,
                              status=msg.get("status") or msg.get("response"))
            if t == "cas_response":
                p.answered = True
            if msg.get("status") == "delivered":
                self.stats["delivered"] += 1
            self.reply_to_source(p, out)
            done = (t == "cas_response" or msg.get("status") == "rejected"
                    or (t == "dl_status" and p.kind not in ("nine_line", "mission")))
            if done:
                self.pending.pop(p.ref, None)
        elif t in ("spi", "spi_stop"):
            out = dict(msg)
            out["dcs_unit"] = s.unit
            self.spi_to_jtacs(s, out)
        elif t == "cot_out":
            xml = str(msg.get("xml", ""))
            if len(xml) > MAX_COT:
                return
            ev = cot_parse(xml)
            uid = cot_uid(s.unit)
            if not ev or ev["uid"] not in (uid, uid + ".SPI"):
                return                       # only the jet's own PPLI / SPI
            s.cot_types[ev["uid"]] = ev["type"]
            if ev["uid"] == uid:
                if ev["callsign"]:
                    s.cot_callsign = ev["callsign"]
                s.pos, s.video_url = ppli_state(ev)
                if _float(msg.get("alt_m")) is not None:
                    s.pos["alt_m"] = _float(msg["alt_m"])    # MSL; the event has CoT's HAE
                s.pos_t = time.monotonic()
            self.cot_broadcast(self.jet_cot(with_stream_endpoint(restamp(xml, ev)), self.cfg["cot_tcp"]["frame"]), s.side, None)
        elif t == "video_lease":
            # the pilot pressed START STREAM: that pilot's CloudTAK lease
            if not self.video.rate.ok(VideoLeases.pilot_key(s.ucid, s.name, s.unit), time.monotonic()):
                sess.send({"type": "video_lease", "ok": False, "reason": "too many lease requests, wait a moment"})
                return
            task = asyncio.ensure_future(self.video_lease(sess, s))
            self.tasks.add(task)
            task.add_done_callback(self.tasks.discard)

    async def video_lease(self, sess: ClientSession, s: Slot):
        fields = {"callsign": s.cot_callsign or s.callsign or s.unit, "unit": s.unit, "player": s.name}
        name = str(self.cfg["video"].get("name") or "DCS TGP {player}")
        for k, v in fields.items():
            name = name.replace("{" + k + "}", re.sub(r'[\x00-\x1f"\\]', "", str(v)))
        try:
            out = await self.video.lease(VideoLeases.pilot_key(s.ucid, s.name, s.unit),
                                         name.strip()[:80] or "DCS TGP", s.name)
        except Exception as e:  # never let a lease problem take the client's connection down
            log.exception("video lease for %s", s.unit)
            out = {"type": "video_lease", "ok": False, "reason": f"hub error ({type(e).__name__})"}
        # the lease path is what lets someone publish or watch: it stays out of the logs
        self.events.write("video_lease", unit=s.unit, player=s.name, ok=out.get("ok"),
                          lease=out.get("name"), reason=out.get("reason"))
        log.info("video lease for %s (%s): %s", s.unit, s.name,
                 f"ok, \"{out.get('name')}\"" if out.get("ok") else out.get("reason"))
        if s.client is sess:
            sess.send(out)

    # ---------------------------------------------------------- outputs to JTACs
    def reply_to_source(self, p: Pending, obj: dict):
        """Tell every sender of this tasking."""
        obj.setdefault("version", 1)
        obj.setdefault("id", p.msg_id)
        if obj.get("type") == "cas_response":
            p.response = obj
        elif obj.get("type") == "cas_status":
            p.status = obj
            if obj.get("status") == "rejected" and self.recent.get((p.unit, p.msg_id)) is p:
                del self.recent[(p.unit, p.msg_id)]      # a resend may try again
        for src in [p.source, *p.others]:
            self.reply_one(p, src, dict(obj))

    def reply_one(self, p: Pending, src: dict, obj: dict):
        obj.setdefault("version", 1)
        obj.setdefault("id", p.msg_id)
        if p.unit != "-":
            obj.setdefault("dcs_unit", p.unit)
        if src["kind"] == "udp":
            self.udp_send(src["host"], src["port"], obj)
        elif src["kind"] in ("cot", "tak"):
            text = self.reply_text(p, obj)
            if text:
                s = self.find_slot(p.unit)
                cs = (s.cot_callsign or s.callsign or s.unit) if s else p.unit
                xml = self.tak_chat(cot_uid(p.unit), cs, src["uid"], src["callsign"], text)
                if src["kind"] == "cot":
                    self.cot_to_uid(src["uid"], xml)
                elif self.tak:
                    self.tak.chat(p.unit, src["uid"], xml)

    def tak_chat(self, sender_uid: str, sender_cs: str, dest_uid: str, dest_cs: str, text: str) -> str:
        return geochat(sender_uid, sender_cs, dest_uid, dest_cs, text, self.jet_type(sender_uid))

    def jet_type(self, uid: str) -> str:
        """The CoT type a jet reports, else the configured one."""
        for s in self.slots.values():
            if uid in s.cot_types:
                return s.cot_types[uid]
        return self.cfg["cot_tcp"]["chat_sender_type"]

    @staticmethod
    def reply_text(p: Pending, obj: dict) -> Optional[str]:
        unit, ref = p.unit, p.msg_id
        if obj.get("type") == "cas_response":
            secs = obj.get("seconds")
            return f"{unit}: {obj.get('response')}, 9-line {ref}" + (f" ({secs:.0f} s)" if isinstance(secs, (int, float)) else "")
        if obj.get("status") in ("rejected", "cancelled", "unassigned", "fallback"):
            return f"{unit}: 9-line {ref} {obj.get('status').upper()}" + (f": {obj.get('reason')}" if obj.get("reason") else "")
        return None

    def udp_send(self, host: str, port: int, obj: dict):
        if self.udp:
            self.udp.sendto(json.dumps(obj, separators=(",", ":")).encode(), (host, int(port)))

    def spi_subscribe(self, reply: tuple):
        now = time.time()
        if reply not in self.udp_subs and len(self.udp_subs) >= MAX_UDP_SUBS:
            self.udp_subs = {k: exp for k, exp in self.udp_subs.items() if exp >= now}
        if reply in self.udp_subs or len(self.udp_subs) < MAX_UDP_SUBS:
            self.udp_subs[reply] = now + float(self.cfg["jtac_udp"]["spi_subscribe_s"])

    def spi_to_jtacs(self, s: Slot, msg: dict):
        now = time.time()
        for (host, port), exp in list(self.udp_subs.items()):
            if exp < now:
                self.udp_subs.pop((host, port), None)
            elif coalition_id(self.cfg["jtac_udp"]["coalition"]) in (None, s.side):
                out = dict(msg)
                lat, lon = _float(msg.get("lat")), _float(msg.get("lon"))
                if lat is not None and lon is not None:
                    out["lat"], out["lon"], out["coord_frame"] = self.pos_out(lat, lon, self.udp_frame((host, port)))
                self.udp_send(host, port, out)

    # ---------------------------------------------------------- jet roster (ArmaTAK's proxy aircraft)
    def udp_frame(self, reply: tuple) -> str:
        """The frame ("arma" or "wgs84") a UDP sender works in."""
        return "wgs84" if reply in self.udp_wgs84 else self.cfg["jtac_udp"]["frame"]

    def roster_jets(self, side: Optional[int], mono: float, frame: str = "wgs84") -> list:
        """The jets on `side` (None: all), as the roster message lists them.
        Positions are the jet's own PPLI, placed for a consumer of `frame`."""
        out = []
        for s in sorted(self.slots.values(), key=lambda x: x.unit):
            if side is not None and s.side != side:
                continue
            j = {"dcs_unit": s.unit, "cot_uid": cot_uid(s.unit),
                 "callsign": s.cot_callsign or s.callsign or s.unit,
                 "side": SIDE_NAMES.get(s.side, "neutral"), "unit_type": s.unit_type,
                 "linked": s.client is not None}
            if s.client and s.pos and mono - s.pos_t <= ROSTER_POS_MAX_AGE_S:
                j.update(s.pos)
                j["lat"], j["lon"], j["coord_frame"] = self.pos_out(j["lat"], j["lon"], frame)
                if s.video_url:
                    j["video_url"] = s.video_url
            out.append(j)
        return out

    def send_roster(self, subs: list):
        """The whole roster to each of `subs`, split over small datagrams."""
        if not subs:
            return
        self.roster_seq += 1
        side = coalition_id(self.cfg["jtac_udp"]["coalition"])
        by_frame = {}
        for sub in subs:
            by_frame.setdefault(self.udp_frame(sub), []).append(sub)
        for frame, group in by_frame.items():
            jets = self.roster_jets(side, time.monotonic(), frame)
            chunks, size = [[]], 0
            for j in jets:
                n = len(json.dumps(j, separators=(",", ":"))) + 1
                if chunks[-1] and size + n > ROSTER_JETS_BYTES:
                    chunks.append([])
                    size = 0
                chunks[-1].append(j)
                size += n
            for host, port in group:
                for i, chunk in enumerate(chunks, 1):
                    self.udp_send(host, port, {"type": "roster", "version": 1, "seq": self.roster_seq, "part": i,
                                               "parts": len(chunks), "jets": chunk})

    def roster_live_subs(self, mono: float) -> list:
        self.roster_subs = {k: exp for k, exp in self.roster_subs.items() if exp >= mono}
        return list(self.roster_subs)

    def publish_roster_changes(self):
        """Send at once when a jet joined, left, linked or unlinked."""
        now = sorted((s.unit, s.side, s.client is not None) for s in self.slots.values())
        if now != self.roster_sent:
            self.roster_sent = now
            self.send_roster(self.roster_live_subs(time.monotonic()))

    def roster_tick(self, mono: float):
        self.publish_roster_changes()
        if mono >= self.roster_due:
            self.roster_due = mono + float(self.cfg["jtac_udp"]["roster_interval_s"])
            self.send_roster(self.roster_live_subs(mono))

    def roster_subscribe(self, reply: tuple):
        mono = time.monotonic()
        live = self.roster_live_subs(mono)
        new = reply not in self.roster_subs
        if new and len(live) >= MAX_UDP_SUBS:
            return
        self.roster_subs[reply] = mono + float(self.cfg["jtac_udp"]["roster_subscribe_s"])
        if new:
            self.send_roster([reply])

    def cot_to_euds(self, xml: str, side: Optional[int], skip: Optional[CotConn] = None):
        for c in list(self.cot_conns):
            if c is skip:
                continue
            if side is not None and c.coalition is not None and c.coalition != side:
                continue
            c.send(xml)

    def cot_broadcast(self, xml: str, side: Optional[int], skip: Optional[CotConn]):
        self.cot_to_euds(xml, side, skip)
        if skip is None and self.tak:           # a jet's own PPLI / SPI
            self.tak.jet_cot(xml, side)

    def cot_to_uid(self, uid: str, xml: str):
        for c in self.cot_conns:
            if uid in c.uids:
                c.send(xml)
                return

    # ---------------------------------------------------------- repeats
    def repeat_of(self, unit: str, msg_id: str, content: str, source: dict) -> bool:
        """True when this 9-line was just sent to this jet: it is not sent
        again, and its sender hears what the first one hears. Changed content
        is an edit, and goes through."""
        p = self.recent.get((unit, msg_id))
        window = float(self.cfg["routing"]["repeat_s"])
        if not p or p.content != content or time.time() - p.t > window:
            return False
        slot = self.find_slot(unit)
        if not p.response and (not slot or p.session is not slot.client):
            return False              # the jet's client changed: it may not have it

        def who(s):
            return (s["kind"], s.get("host"), s.get("port"), s.get("uid") or s.get("peer"))

        if who(source) not in [who(s) for s in (p.source, *p.others)]:
            p.others.append(source)
            for obj in (p.status, p.response):
                if obj:
                    self.reply_one(p, source, dict(obj))
        self.events.write("repeat", ref=p.ref, unit=unit, id=msg_id, input=source["kind"])
        return True

    def remember(self, p: Pending, s: Slot):
        p.session = s.client
        if p.content and float(self.cfg["routing"]["repeat_s"]) > 0:
            self.recent[(p.unit, p.msg_id)] = p

    # ---------------------------------------------------------- tasking
    def task(self, msg: dict, source: dict, src_side: Optional[int]) -> str:
        """Route one cas_request / dl_message from a JTAC input. Returns the ref."""
        ref = self.new_ref()
        unit = ((msg.get("recipient") or {}).get("dcs_unit")) or ""
        kind = msg.get("kind") or ("nine_line" if msg.get("type") == "cas_request" else "")
        msg_id = str(msg.get("id") or ref)
        self.stats["tasked"] += 1
        s = self.find_slot(unit)
        self.events.write("received", ref=ref, input=source["kind"], id=msg_id, type=msg.get("type"),
                          kind=kind, to=unit)
        if not s or (src_side is not None and s.side != src_side):
            why = "no aircraft named" if not unit else (f"{unit} is not on the server" if not s
                                                         else f"{unit} is not on your coalition")
            self.to_unassigned(ref, source, why, f"{msg.get('type')} {msg_id} to {unit or '-'}", msg_id)
            return ref
        content = ""
        if kind == "nine_line" and msg.get("id") is not None:
            content = json.dumps([msg.get(k) for k in ("nineline", "coord_frame", "lat", "lon", "elev_ft", "text", "lines")],
                                 sort_keys=True, default=str)
            if self.repeat_of(s.unit, msg_id, content, source):
                return ref
        p = Pending(ref=ref, unit=s.unit, source=source, msg_id=msg_id, kind=kind, t=time.time(), content=content)
        if not self.hold(p):
            return ref
        self.remember(p, s)
        if s.client:
            m = dict(msg)
            m["recipient"] = {"dcs_unit": s.unit}
            s.client.send({"type": "deliver", "ref": ref, "msg": m, "hub_ms": now_ms()})
            self.events.write("routed", ref=ref, unit=s.unit, via="client")
        else:
            self.fallback(p, s, msg)
        return ref

    def hold(self, p: Pending) -> bool:
        """Keep a tasking until it is answered. False (and the sender is told)
        when too many are already waiting."""
        if len(self.pending) >= MAX_PENDING:
            self.stats["rejected_inputs"] += 1
            self.reply_to_source(p, {"type": "cas_status", "status": "rejected", "reason": "hub is busy"})
            return False
        self.pending[p.ref] = p
        return True

    def fallback(self, p: Pending, s: Slot, msg: dict):
        mode = self.cfg["routing"]["fallback"]
        lat, lon, lines = fallback_content(msg)
        if mode == "f10" and self.server_hook:
            self._server_send({"type": "fallback", "ref": p.ref, "unit": s.unit, "group_id": s.group_id,
                               "lat": lat, "lon": lon, "lines": lines})
            self.stats["fallback"] += 1
            self.events.write("routed", ref=p.ref, unit=s.unit, via="fallback")
            self.reply_to_source(p, {"type": "cas_status", "status": "fallback",
                                     "reason": "jet has no DCS Data Gateway; sent as F10 mark and text"})
        else:
            self.reply_to_source(p, {"type": "cas_status", "status": "rejected",
                                     "reason": "jet has no DCS Data Gateway linked"})
            self.pending.pop(p.ref, None)

    def to_unassigned(self, ref: str, source: dict, why: str, summary: str, msg_id: str):
        self.stats["unassigned"] += 1
        self.unassigned.append(Unassigned(ref=ref, t=time.time(), source=source, why=why, summary=summary[:200]))
        del self.unassigned[:-MAX_UNASSIGNED]
        self.events.write("unassigned", ref=ref, why=why)
        log.info("unassigned %s: %s (%s)", ref, summary, why)
        p = Pending(ref=ref, unit="-", source=source, msg_id=msg_id, kind="", t=time.time())
        self.reply_to_source(p, {"type": "cas_status", "id": msg_id, "status": "unassigned", "reason": why})

    def refuse_address(self, name: str, host: str):
        """Counts a sender that `allow` keeps out. Logs one a minute for each
        input, so a host can see why a JTAC gets no answer but a flood of
        (forged) addresses cannot fill the log."""
        self.stats["rejected_inputs"] += 1
        now = time.monotonic()
        last, more = self.refused_at.get(name, (-60.0, 0))
        if now - last < 60:
            self.refused_at[name] = (last, more + 1)
            return
        self.refused_at[name] = (now, 0)
        ip = ipaddress.ip_address(host.split("%")[0])
        host = str(getattr(ip, "ipv4_mapped", None) or ip)      # as `allow` must name it
        log.warning("%s: refused %s, not in allow%s. To let a JTAC in, list the address in allow under [%s] and restart "
                    "the hub. A list you set replaces the default, so keep 127.0.0.1/32 and your local network in it",
                    name, host, f" ({more} more refused since the last line like this)" if more else "", name)

    # ---------------------------------------------------------- JTAC UDP (cas_request JSON)
    def on_udp(self, data: bytes, addr):
        host, port = addr[0], addr[1]
        c = self.cfg["jtac_udp"]
        if not addr_allowed(host, c["allow"]):
            self.refuse_address("jtac_udp", host)
            return
        if len(data) > MAX_JSON:
            self.stats["rejected_inputs"] += 1
            return
        msg = load_json(data)
        if isinstance(msg, dict) and msg.get("type") == "keepalive":
            # a JTAC waiting for a WILCO keeps their router's UDP mapping open;
            # with "roster": true it also asks for the jet list (and SPI)
            if msg.get("roster") is True:
                reply = (host, port if msg.get("reply_to") == "source" else int(c["reply_port"]))
                self.spi_subscribe(reply)
                self.roster_subscribe(reply)
            return
        if not isinstance(msg, dict) or msg.get("type") not in ("cas_request", "dl_message"):
            self.stats["rejected_inputs"] += 1
            return
        # A home router lets an answer in only on the port the message left
        # from, so a sender that listens there asks for it. Others (older
        # ArmaTAK, the test tools) listen on reply_port.
        reply = (host, port if msg.get("reply_to") == "source" else int(c["reply_port"]))
        self.spi_subscribe(reply)
        said = str(msg.get("coord_frame") or "")
        if said in ("wgs84", "dcs") and len(self.udp_wgs84) < MAX_UDP_SUBS:
            self.udp_wgs84.add(reply)
        elif said.startswith("arma"):
            self.udp_wgs84.discard(reply)
        if msg.get("roster") is True:
            self.roster_subscribe(reply)
        if msg.get("kind") == "subscribe":
            return
        if not self.rate.ok("udp:" + host, time.time()):
            self.udp_send(host, reply[1], {"type": "cas_status", "version": 1, "id": msg.get("id"),
                                           "status": "rejected", "reason": "rate limit"})
            return
        err = validate_tasking(msg)
        if not err and msg.get("type") == "cas_request":
            err = self.check_sender_clock(host, msg.get("received_ms"))
        if not err:
            msg, err = self.place_tasking(msg, c["frame"])
        if err:
            self.udp_send(host, reply[1], {"type": "cas_status", "version": 1, "id": msg.get("id"),
                                           "status": "rejected", "reason": err})
            return
        self.task(msg, {"kind": "udp", "host": host, "port": reply[1]}, coalition_id(c["coalition"]))

    def check_sender_clock(self, host: str, received_ms) -> Optional[str]:
        """received_ms is stamped by the sender's PC. Its difference from the
        hub's clock is logged once per sender; only a wildly old one is refused."""
        sent = _float(received_ms)
        if sent is None or sent <= 1e12:
            return None
        behind = time.time() - sent / 1000
        if host not in self.skew_seen:
            if len(self.skew_seen) >= 1024:
                self.skew_seen.clear()
            self.skew_seen.add(host)
            log.info("sender %s: its clock is %.0f s %s the hub's", host, abs(behind),
                     "behind" if behind >= 0 else "ahead of")
        limit = float(self.cfg["routing"]["max_skew_s"])
        if limit > 0 and behind > limit:
            return f"stale: the sender's clock is {behind:.0f} s behind the hub's, or the 9-line is that old"
        return None

    # ---------------------------------------------------------- CoT stream (ATAK / WinTAK)
    async def on_cot(self, reader, writer):
        peer = writer.get_extra_info("peername")
        c = self.cfg["cot_tcp"]
        if not addr_allowed(peer[0], c["allow"]):
            self.refuse_address("cot_tcp", peer[0])
            writer.close()
            return
        same = sum(1 for x in self.cot_conns if x.peer.rsplit(":", 1)[0] == peer[0])
        if same >= int(c.get("max_conns_per_addr", 4)) or len(self.cot_conns) >= int(c.get("max_conns", 64)):
            self.stats["rejected_inputs"] += 1
            log.warning("EUD %s refused: connection limit (%d from it, %d in all)", peer[0], same, len(self.cot_conns))
            writer.close()
            return
        conn = CotConn(self, reader, writer, f"{peer[0]}:{peer[1]}", coalition_id(c["coalition"]))
        self.cot_conns.append(conn)
        cn = peer_cn(writer)
        log.info("EUD connected %s%s", conn.peer, f" (certificate {cn})" if cn else "")
        sock = writer.get_extra_info("socket")
        if sock is not None:
            try:
                sock.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
            except OSError:
                pass
        # A tablet that vanished without closing would otherwise hold one of
        # its address's few connections until the hub restarts.
        idle = float(c.get("idle_timeout_s", 300)) or None
        buf = ""
        try:
            while True:
                data = await asyncio.wait_for(reader.read(65536), idle)
                if not data:
                    break
                buf += data.decode("utf-8", "replace")
                if len(buf) > 1024 * 1024:
                    break
                events, buf = split_cot_stream(buf)
                for x in events:
                    if len(x) <= MAX_COT:
                        self.cot_event(conn, x)
        except asyncio.TimeoutError:
            log.info("EUD %s sent nothing for %.0f s: closed", conn.peer, idle)
        except OSError:
            pass
        finally:
            self.cot_conns.remove(conn)
            writer.close()
            log.info("EUD disconnected %s (%s)", conn.peer, conn.callsign)

    def cot_event(self, conn: CotConn, xml: str):
        ev = cot_parse(xml)
        if not ev:
            return
        uid, typ = ev["uid"], ev["type"]
        if typ == "t-x-c-t":         # TAK ping
            conn.send(f'<?xml version="1.0"?><event version="2.0" uid="{xml_esc(uid)}" type="t-x-c-t-r" '
                      f'how="h-g-i-g-o" time="{now_iso()}" start="{now_iso()}" stale="{now_iso(time.time() + 20)}">'
                      '<point lat="0" lon="0" hae="0" ce="9999999" le="9999999"/><detail/></event>')
            return
        if uid.startswith("DCS-"):
            return                   # only jets (through their client link) speak for DCS- uids
        if typ.startswith("a-") and ev["callsign"] and "<__chat" not in xml:
            if not conn.uids or uid in conn.uids:
                conn.uids.add(uid)
                conn.callsign = ev["callsign"]
        self.cot_cache[uid] = ev
        if len(self.cot_cache) > 5000:
            self.cot_cache.pop(next(iter(self.cot_cache)))
        if ev["nineline"] is not None:
            self.cot_nineline(conn, ev)
            return
        if self.cfg["cot_tcp"]["relay_between_euds"]:
            dests = ev["dests"]
            if dests:
                for d in dests:
                    if d["uid"]:
                        self.cot_to_uid(d["uid"], xml)
                    else:
                        for c in self.cot_conns:
                            if c is not conn and c.callsign == d["callsign"]:
                                c.send(xml)
            else:
                self.cot_broadcast(xml, conn.coalition, conn)

    def cot_nineline(self, conn: CotConn, ev: dict):
        sender_uid = next(iter(conn.uids), "")
        source = getattr(conn, "source", None) or {"kind": "cot", "uid": sender_uid, "callsign": conn.callsign, "peer": conn.peer}
        if not self.rate.ok("cot:" + conn.peer.rsplit(":", 1)[0], time.time()):
            return                   # per address, so reconnecting does not reset it
        targets = []
        for d in ev["dests"]:
            s = None
            if d["uid"].startswith("DCS-"):
                s = next((x for x in self.slots.values() if cot_uid(x.unit) == d["uid"]), None)
            s = s or self.find_slot(d["callsign"]) or self.find_slot(d["uid"])
            if s and s not in targets:
                targets.append(s)
        msg_id = ev["uid"][:64]
        nl = ev["nineline"]
        context = []
        for k in ("line_1_uid", "line_9_uid", "closestUID"):
            ref_ev = self.cot_cache.get(nl.get(k, ""))
            if ref_ev:
                context.append(ref_ev["xml"])
        moved = {}
        if self.placement and self.cfg["cot_tcp"]["frame"] == "arma":
            lat, lon = self.placement.to_dcs(ev["lat"], ev["lon"])
            # for the sender's own magnetic variation (lines 2 and 9)
            moved["sender_pos"] = {"lat": ev["lat"], "lon": ev["lon"]}
            ev = dict(ev, lat=lat, lon=lon, xml=self.placement.shift_cot(ev["xml"], to_dcs=True))
            context = [self.placement.shift_cot(x, to_dcs=True) for x in context]
        if not targets:
            ref = self.new_ref()
            self.events.write("received", ref=ref, input=source["kind"], id=msg_id, type="nineline",
                              to=",".join(d["callsign"] or d["uid"] for d in ev["dests"]))
            why = "9-line not addressed to a jet" if not ev["dests"] else "addressee is not a jet on the server"
            self.to_unassigned(ref, source, why, f"CoT 9-line {msg_id}", msg_id)
            return
        for s in targets:
            ref = self.new_ref()
            self.stats["tasked"] += 1
            self.events.write("received", ref=ref, input=source["kind"], id=msg_id, type="nineline", to=s.unit)
            if conn.coalition is not None and s.side != conn.coalition:
                self.to_unassigned(ref, source, f"{s.unit} is not on your coalition", f"CoT 9-line {msg_id}", msg_id)
                continue
            content = json.dumps([nl, ev["lat"], ev["lon"]], sort_keys=True, default=str)
            if self.repeat_of(s.unit, msg_id, content, source):
                continue
            p = Pending(ref=ref, unit=s.unit, source=source, msg_id=msg_id, kind="nine_line", t=time.time(),
                        content=content)
            if not self.hold(p):
                continue
            self.remember(p, s)
            if s.client:
                s.client.send({"type": "cot", "ref": ref, "xml": ev["xml"], "context": context, "hub_ms": now_ms(), **moved})
                self.events.write("routed", ref=ref, unit=s.unit, via="client")
            else:
                self.fallback(p, s, cot_nineline_as_request(ev))

    # ---------------------------------------------------------- housekeeping
    async def housekeeping(self):
        while True:
            await asyncio.sleep(1)
            self.tick(time.time(), time.monotonic())
            self.roster_tick(time.monotonic())

    def tick(self, now: float, mono: float):
        h, r = self.cfg["hub"], self.cfg["routing"]
        for s in self.slots.values():
            if not s.client:
                # A pilot without the mod sees every pairing line in chat, so
                # the wait doubles with each one sent, up to ten minutes.
                base = float(h["pair_resend_s"])
                if now - s.last_pair > min(base * 2 ** min(s.pair_tries, 10), max(600.0, base)):
                    if self.send_pair(s, now):
                        s.pair_tries += 1
            elif mono - s.client.last_rx > float(h["client_timeout_s"]):
                log.info("client for %s timed out", s.unit)
                s.client.ws.close()
                s.client = None
        for ref, p in list(self.pending.items()):
            if now - p.t > float(r["pending_ttl_s"]):
                if not p.answered:
                    self.reply_to_source(p, {"type": "cas_status", "status": "cancelled", "reason": "no reply"})
                self.pending.pop(ref, None)
        for key, p in list(self.recent.items()):
            if now - p.t > float(r["repeat_s"]):
                del self.recent[key]
        self.unassigned = [u for u in self.unassigned if now - u.t < float(r["unassigned_ttl_s"])]

    # ---------------------------------------------------------- status page
    def status(self) -> dict:
        return {
            "hub": VERSION, "time": now_iso(), "server_hook": self.server_hook is not None,
            "jets": [{"unit": s.unit, "callsign": s.cot_callsign or s.callsign, "player": s.name, "side": s.side,
                      "type": s.unit_type, "linked": s.client is not None,
                      "client": s.client.info if s.client else None} for s in self.slots.values()],
            "euds": [{"peer": c.peer, "callsign": c.callsign} for c in self.cot_conns],
            "pending": [{"ref": p.ref, "unit": p.unit, "id": p.msg_id, "input": p.source["kind"],
                         "age_s": round(time.time() - p.t)} for p in self.pending.values()],
            "unassigned": [{"ref": u.ref, "why": u.why, "what": u.summary, "age_s": round(time.time() - u.t)}
                           for u in self.unassigned],
            "stats": self.stats,
            "tak_server": self.tak.status() if self.tak else None,
            "video": {"enabled": self.video.enabled, "problem": self.video.problem or None,
                      "server": self.video.base or None, "granted": self.video.granted,
                      # by player name: the key is the pilot's UCID, which is not shown
                      "leases": [{"player": v.get("player"), "name": v.get("name"),
                                  "expires": v.get("expires") and now_iso(v["expires"])}
                                 for v in self.video.leases.values()]},
        }

    async def http_status(self, writer, path: str, headers: Optional[dict] = None):
        tok = self.cfg["hub"]["admin_token"]
        headers = headers or {}
        auth = headers.get("authorization", "")
        given = auth[7:].strip() if auth.lower().startswith("bearer ") else headers.get("x-admin-token", "")
        if not given and self.cfg["hub"].get("status_token_in_url"):
            q = path.split("?", 1)[1] if "?" in path else ""
            given = dict(kv.split("=", 1) for kv in q.split("&") if "=" in kv).get("token", "")
        if path.startswith("/status") and tok and given and secrets.compare_digest(given, tok):
            body, code = json.dumps(self.status(), indent=1).encode(), "200 OK"
        else:
            body, code = b'{"hub":"armatak-sadl-hub"}', "200 OK" if path == "/" else "404 Not Found"
        writer.write(f"HTTP/1.1 {code}\r\nContent-Type: application/json\r\nContent-Length: {len(body)}\r\n"
                     "Connection: close\r\n\r\n".encode() + body)
        try:
            await writer.drain()
        finally:
            writer.close()

    # ---------------------------------------------------------- start
    async def start(self, ssl_ctx: Optional[ssl.SSLContext]):
        c = self.cfg
        loop = asyncio.get_running_loop()
        self.servers.append(await asyncio.start_server(self.on_client, c["clients"]["host"], c["clients"]["port"],
                                                       ssl=ssl_ctx))
        self.servers.append(await asyncio.start_server(self.on_server_hook, c["server_hook"]["host"],
                                                       c["server_hook"]["port"], limit=MAX_HOOK_LINE))
        if c["cot_tcp"]["enabled"]:
            self.servers.append(await asyncio.start_server(self.on_cot, c["cot_tcp"]["host"], c["cot_tcp"]["port"],
                                                           ssl=make_cot_ssl(c)))
        for name in ("jtac_udp", "cot_tcp"):
            ci = c[name]
            if not ci["enabled"]:
                continue
            if not ci["allow"]:
                log.warning("%s: allow is empty, so no one can send to it", name)
            elif (is_open(ci["allow"]) and not str(ci["host"]).startswith("127.")
                  and not (name == "cot_tcp" and ci.get("client_ca"))):
                log.warning("%s: allow = any on %s:%s -- anyone who finds the port can task jets%s", name,
                            ci["host"], ci["port"],
                            " and read every jet's position" if name == "cot_tcp" and ci.get("relay_between_euds") else "")
        if c["jtac_udp"]["enabled"]:
            hub = self

            class Proto(asyncio.DatagramProtocol):
                def datagram_received(self, data, addr):
                    try:
                        hub.on_udp(data, addr)
                    except Exception:
                        log.exception("udp input")

            self.udp, _ = await loop.create_datagram_endpoint(Proto, local_addr=(c["jtac_udp"]["host"],
                                                                                c["jtac_udp"]["port"]))
        if c["tak_server"]["enabled"]:
            self.start_tak(c["tak_server"])
        self.servers.append(asyncio.ensure_future(self.housekeeping()))

    def start_tak(self, cfg: dict):
        """A bad TAK Server setup is logged; the other inputs keep working."""
        try:
            from tak_server import TakServerLink
            self.tak = TakServerLink(self, cfg, coalition_id(cfg["coalition"]),
                                     cot_parse, split_cot_stream, cot_uid)
        except (OSError, ValueError) as e:      # SSLError is an OSError
            log.error("tak_server is off: %s", e)

    def ports(self) -> dict:
        out = {}
        names = ["clients", "server_hook"] + (["cot_tcp"] if self.cfg["cot_tcp"]["enabled"] else [])
        for n, s in zip(names, [s for s in self.servers if hasattr(s, "sockets")]):
            out[n] = s.sockets[0].getsockname()[1]
        if self.udp:
            out["jtac_udp"] = self.udp.get_extra_info("sockname")[1]
        return out

    async def stop(self):
        if self.tak:
            await self.tak.stop()
        for s in self.servers:
            if hasattr(s, "close"):
                s.close()
            elif hasattr(s, "cancel"):
                s.cancel()
        if self.udp:
            self.udp.close()


# ------------------------------------------------------------------ validation
def _num(v, lo, hi) -> bool:
    return isinstance(v, (int, float)) and not isinstance(v, bool) and lo <= v <= hi


def validate_tasking(msg: dict) -> Optional[str]:
    """Strict-enough checks before a tasking goes anywhere near a jet."""
    if not isinstance(msg.get("recipient") or {}, dict):
        return "bad recipient"
    if msg.get("id") is not None and (not isinstance(msg["id"], (str, int)) or len(str(msg["id"])) > 64):
        return "bad id"
    text_total = sum(len(str(v)) for v in _walk(msg))
    if text_total > 8000:
        return "too much text"
    if msg.get("type") == "cas_request":
        nl = msg.get("nineline")
        if not isinstance(nl, dict):
            return "no nineline"
        lat, lon = _float(nl.get("lat")), _float(nl.get("lon"))
        if lat is None or lon is None or not (-90 <= lat <= 90 and -180 <= lon <= 180):
            return "target position missing or out of range"
    else:
        if msg.get("kind") not in ("nine_line", "mission", "text", "point", "drop", "subscribe"):
            return "unknown kind"
        for k in ("lat", "lon"):
            if k in msg and not _num(msg[k], -180, 180):
                return "position out of range"
        lines = msg.get("lines")
        if lines is not None and (not isinstance(lines, list) or len(lines) > 20):
            return "bad lines"
    return None


def _float(v) -> Optional[float]:
    try:
        f = float(v)
    except (TypeError, ValueError):
        return None
    return f if math.isfinite(f) else None


def _walk(v):
    if isinstance(v, dict):
        for x in v.values():
            yield from _walk(x)
    elif isinstance(v, list):
        for x in v:
            yield from _walk(x)
    else:
        yield v


def fallback_content(msg: dict) -> tuple[Optional[float], Optional[float], list[str]]:
    """Position and text lines for an F10 mark + group text (jet without the mod)."""
    lat = lon = None
    lines: list[str] = []
    if msg.get("type") == "cas_request" or msg.get("kind") == "nine_line":
        nl = msg.get("nineline") or {}
        lat, lon = _float(nl.get("lat")), _float(nl.get("lon"))
        src = msg.get("source")
        frm = nl.get("sender") or msg.get("from") or (src if isinstance(src, str) else None) or "JTAC"
        lines.append(f"9-LINE from {frm}")
        dist = _float(nl.get("distance_m")) or _float(nl.get("distance"))
        km = str(nl.get("munition_category") or "").lower() == "rotary"
        for k, lab, v in (("ip_name", "1 IP", None), ("heading", "2 HDG", None),
                          ("distance", "3 DIST", (f"{dist / 1000:.1f} KM" if km else f"{dist / 1852:.1f} NM") if dist else None),
                          ("hae", "4 ELEV", None), ("description", "5 TGT", None),
                          ("mark_type", "7 MARK", None), ("laser_code", "LASER", None),
                          ("friendly_text", "8 FRIENDLIES", None), ("egress_name", "9 EGRESS", None),
                          ("munition", "ORD", None)):
            v = v if v is not None else nl.get(k)
            if v not in (None, ""):
                lines.append(f"{lab}: {v}")
    else:
        lat, lon = _float(msg.get("lat")), _float(msg.get("lon"))
        lines.append(f"DATALINK from {msg.get('from') or 'JTAC'}")
        if msg.get("text"):
            lines.append(str(msg["text"]))
        lines += [str(x) for x in (msg.get("lines") or [])]
    if lat is not None and lon is not None:
        lines.append(f"TGT {lat:.5f} {lon:.5f}")
    return lat, lon, [l[:120] for l in lines[:14]]


def cot_nineline_as_request(ev: dict) -> dict:
    nl = ev["nineline"] or {}
    return {"type": "cas_request", "id": ev["uid"],
            "nineline": {"lat": ev["lat"], "lon": ev["lon"], "sender": ev.get("callsign") or "JTAC",
                         "ip_name": nl.get("line_1", ""), "heading": nl.get("line_2", ""),
                         "description": nl.get("line_5_description", ""),
                         "mark_type": nl.get("line_7", ""), "egress_name": nl.get("line_9", "")}}


# ------------------------------------------------------------------ console
# The hub is one thread, and on Windows its console window can stop taking
# output: a click in it starts a text selection (QuickEdit), and until Enter
# or Esc is pressed every write to the window waits. A log line written
# straight to it stopped the whole hub. So the running hub never writes to
# the console itself: its log goes through a queue to a thread that does, and
# mouse selection is switched off in its window for as long as it runs.
LOG_QUEUE = 2000                                # log lines that may wait for the console
QUICK_EDIT, EXTENDED_FLAGS = 0x0040, 0x0080     # console input mode bits


class _Enqueue(logging.handlers.QueueHandler):
    """Puts a log line on the queue and never waits. Lines that do not fit
    are counted, and the count is logged once there is room again."""

    def __init__(self, q):
        super().__init__(q)
        self.dropped = 0

    def enqueue(self, record):
        try:
            if self.dropped:
                self.queue.put_nowait(logging.LogRecord(
                    record.name, logging.WARNING, __file__, 0,
                    "%d log lines were not written: the console window was not taking them",
                    (self.dropped,), None))
                self.dropped = 0
            self.queue.put_nowait(record)
        except queue.Full:
            self.dropped += 1


class LogWriter:
    """Writes the log from a thread of its own. `handler` goes on the logger;
    `outs` are the handlers that really write."""

    def __init__(self, outs, size: int = LOG_QUEUE):
        self.q: queue.Queue = queue.Queue(size)
        self.outs = list(outs)
        self.handler = _Enqueue(self.q)
        self.thread = threading.Thread(target=self._run, name="hub-log", daemon=True)
        self.thread.start()

    def _run(self):
        while True:
            record = self.q.get()
            if record is None:
                return
            for out in self.outs:
                if record.levelno >= out.level:
                    try:
                        out.handle(record)
                    except Exception:           # a console that went away must not end the log
                        pass

    def stop(self, wait_s: float = 2.0) -> bool:
        """Write what is still waiting, but do not wait long for a console
        that is not taking it. -> False when the thread is still writing: the
        console holds it, and with it the lock of the handler it writes through."""
        until = time.monotonic() + wait_s
        try:
            self.q.put(None, timeout=wait_s)
        except queue.Full:
            return False
        self.thread.join(max(0.0, until - time.monotonic()))
        return not self.thread.is_alive()


def console_input():
    """Windows: the input mode of the console window this process runs in, as
    (get, set). (None, None) where there is no console window."""
    if os.name != "nt":
        return None, None
    import ctypes
    from ctypes import wintypes
    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    k32.CreateFileW.restype = wintypes.HANDLE
    k32.CreateFileW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD, wintypes.LPVOID,
                                wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE]
    k32.GetConsoleMode.restype = wintypes.BOOL
    k32.GetConsoleMode.argtypes = [wintypes.HANDLE, wintypes.LPDWORD]
    k32.SetConsoleMode.restype = wintypes.BOOL
    k32.SetConsoleMode.argtypes = [wintypes.HANDLE, wintypes.DWORD]
    # CONIN$ is the console's input even when the hub was started with its own
    # input redirected. Read and write access, shared, OPEN_EXISTING.
    h = k32.CreateFileW("CONIN$", 0xC0000000, 3, None, 3, 0, None)
    if h is None or h == wintypes.HANDLE(-1).value:
        return None, None

    def get_mode():
        mode = wintypes.DWORD()
        return mode.value if k32.GetConsoleMode(h, ctypes.byref(mode)) else None

    return get_mode, lambda mode: bool(k32.SetConsoleMode(h, mode))


def quick_edit_off(get_mode, set_mode) -> Optional[int]:
    """Switch mouse selection off in the console window. -> the mode to give
    back when the hub stops, or None when nothing was changed (no console
    window, or selection was off already). Windows only acts on the QuickEdit
    bit when the extended flags are sent with it, so they go both ways."""
    mode = get_mode()
    if mode is None or not mode & QUICK_EDIT:
        return None
    if not set_mode((mode & ~QUICK_EDIT) | EXTENDED_FLAGS):
        return None
    return mode | EXTENDED_FLAGS


def guard_console() -> Callable[[], bool]:
    """Call when the hub starts to run. From then on nothing it logs can make
    it wait for the console window. -> what to call once it has stopped. That
    says whether the log was written out: when it was not, the console holds
    the log thread, and anything else that writes to the console would wait
    with it."""
    root = logging.getLogger()
    outs = root.handlers[:]
    writer = LogWriter(outs)
    for h in outs:
        root.removeHandler(h)
    root.addHandler(writer.handler)
    get_mode, set_mode = console_input()
    was = quick_edit_off(get_mode, set_mode) if get_mode else None

    def stopped() -> bool:
        root.removeHandler(writer.handler)
        try:
            written = writer.stop()
        finally:
            # Also when Ctrl+C comes again while the log is waited for: the
            # window may outlive the hub.
            if was is not None:
                set_mode(was)
        for h in outs:
            root.addHandler(h)
        return written

    return stopped


# ------------------------------------------------------------------ main
def make_ssl(cfg: dict) -> tuple[Optional[ssl.SSLContext], str]:
    c = cfg["clients"]
    if not c["tls"]:
        return None, ""
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(c["cert"], c["key"])
    return ctx, cert_pin(c["cert"])


def make_cot_ssl(cfg: dict) -> Optional[ssl.SSLContext]:
    c = cfg["cot_tcp"]
    if not c.get("tls"):
        if c.get("client_ca") and c.get("enabled", True):
            raise SystemExit("cot_tcp.client_ca needs cot_tcp.tls = true")
        return None
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(c.get("cert") or cfg["clients"]["cert"], c.get("key") or cfg["clients"]["key"])
    if c.get("client_ca"):
        ctx.load_verify_locations(c["client_ca"])
        ctx.verify_mode = ssl.CERT_REQUIRED
    return ctx


async def amain(cfg: dict):
    ctx, pin = make_ssl(cfg)
    if cfg["clients"]["tls"] and not cfg["hub"]["public_url"].startswith("wss://"):
        log.warning("clients.tls is on but public_url is not wss://")
    hub = Hub(cfg, pin)
    await hub.start(ctx)
    log.info("gateway hub %s up: %s; certificate pin %s", VERSION, hub.ports(), pin or "(no TLS)")
    await asyncio.Event().wait()


def main(argv=None):
    ap = argparse.ArgumentParser(description="DCS Data Gateway hub")
    ap.add_argument("-c", "--config", help="sadl-hub.toml")
    ap.add_argument("--gen-cert", metavar="CN", help="write a self-signed certificate (clients.cert / clients.key) and exit")
    ap.add_argument("--pin", action="store_true", help="print the certificate pin and exit")
    ap.add_argument("--eud-certs", metavar="HOST",
                    help="write certificates for TLS on the EUD port; HOST is the address the EUDs connect to")
    ap.add_argument("--eud", metavar="NAME", action="append", default=[],
                    help="with --eud-certs: a client certificate for this JTAC (repeat for more)")
    ap.add_argument("--out", default="eud-certs", help="with --eud-certs: the folder (default eud-certs)")
    ap.add_argument("-v", "--verbose", action="store_true")
    a = ap.parse_args(argv)
    logging.basicConfig(level=logging.DEBUG if a.verbose else logging.INFO,
                        format="%(asctime)s %(levelname)s %(message)s")
    cfg = load_config(a.config)
    if a.gen_cert:
        gen_cert(cfg["clients"]["cert"], cfg["clients"]["key"], a.gen_cert)
        print(cert_pin(cfg["clients"]["cert"]))
        return
    if a.pin:
        print(cert_pin(cfg["clients"]["cert"]))
        return
    if a.eud_certs:
        role = "east" if coalition_id(cfg["cot_tcp"]["coalition"]) == 1 else "west"
        files = gen_eud_certs(a.out, a.eud_certs, a.eud, cfg["cot_tcp"]["port"], role)
        print("add to [cot_tcp] in the config:\ntls = true")
        for k, v in files.items():
            print(f"{k} = '{os.path.abspath(v)}'")
        for name in a.eud:
            print(f"give the folder {os.path.join(a.out, name)} to {name} (.p12 password {EUD_P12_PASSWORD})")
        return
    if not cfg["hub"]["admin_token"]:
        raise SystemExit("set hub.admin_token in the config (the server hook uses the same token)")
    stopped = guard_console()
    code = 1
    try:
        asyncio.run(amain(cfg))
        code = 0
    except KeyboardInterrupt:
        code = 0
    finally:
        try:
            written = stopped()
        except KeyboardInterrupt:           # Ctrl+C again while the log was waited for
            written = False
        if not written:
            # The console takes no output and holds the log thread in a write.
            # Python's own way out would wait for that thread without end (it
            # flushes the log handlers as it leaves), and an error could not
            # be shown there either. The hub writes its files as it goes, so
            # nothing is lost by leaving at once.
            os._exit(code)


if __name__ == "__main__":
    main()
