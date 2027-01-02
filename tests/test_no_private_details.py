"""This repo is public. It ships no server: no real TAK or video server, no
certificate or key, no lease. Fails if one gets into a tracked file.

    python tests/test_no_private_details.py

Nothing real is written here: addresses pass only when they are reserved for
examples, private test values, or one of the public sites named below. Use
tak.example.com, video.example.com or 203.0.113.x in code, docs and tests.
"""
import ipaddress
import os
import re
import subprocess
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PUBLIC = {"github.com", "raw.githubusercontent.com", "api.github.com", "objects.githubusercontent.com",
          "www.gnu.org", "fsf.org", "www.python.org", "git-scm.com", "gyan.dev", "www.gyan.dev",
          "parsec.app", "editorconfig.org"}
EXAMPLE_ENDS = (".example", ".invalid", ".test", ".lan", ".localhost")
EXAMPLE_DOMAINS = ("example.com", "example.net", "example.org")
NETS = [ipaddress.ip_network(n) for n in (
    "0.0.0.0/8", "127.0.0.0/8", "224.0.0.0/4", "192.0.2.0/24", "198.51.100.0/24", "203.0.113.0/24",
    # made-up private addresses in the tests and examples
    "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/23", "100.64.0.0/24")]
NOT_ADDRESSES = {"1.1.1.0", "1.2.3.4", "172.32.0.1"}   # version numbers and stand-ins

URL = re.compile(r"\b(?:https?|rtsps?|srt|udp|tcp|wss?|tls|ssl)://([^/\s\"'<>`)\\,;|?#]+)", re.I)
SETTING = re.compile(r"""\b(?:host|server_name|connectString\d*)["']?\s*[=:]\s*["']([A-Za-z0-9.-]+\.[A-Za-z]{2,})\b""")
TAK_PORT = re.compile(r"\b([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+):(?:8089|8443|8446)\b")
IPV4 = re.compile(r"(?<![\w.])((?:\d{1,3}\.){3}\d{1,3})(?![\w.])")
UUID_IN_LINK = re.compile(r"(?:://|publish:)\S*?([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})", re.I)
MADE_UP_PATHS = {"0f8fad5b-d9cb-469f-a165-70867728950e", "3f2b8c1e-aaaa-bbbb-cccc-0123456789ab"}
KEY_FILE = re.compile(r"\.(p12|pfx|pem|key|crt|cer|der|jks)$", re.I)
PEM = re.compile(r"-----BEGIN [A-Z ]*(PRIVATE KEY|CERTIFICATE)-----\s*[A-Za-z0-9+/]{40}")


def allowed_name(host):
    host = host.lower().rstrip(".")
    return ("." not in host or host in PUBLIC or host.endswith(EXAMPLE_ENDS)
            or any(host == d or host.endswith("." + d) for d in EXAMPLE_DOMAINS)
            # the Open Mod Manager repository's address, published before this rule and now shut down
            or host.startswith("omm.")
            or not re.search(r"\.[a-z]{2,}$", host))          # an address (checked as one) or a variable


def allowed_address(text):
    try:
        ip = ipaddress.ip_address(text)
    except ValueError:
        return True                                           # not an address
    return text in NOT_ADDRESSES or any(ip in n for n in NETS)


def made_up(path):
    return path in MADE_UP_PATHS or re.fullmatch(r"(\w)\1{7}-0000-4000-8000-0{11}\d", path) is not None


def problems(text):
    """-> [(line number, what)]. The line is named, not quoted."""
    out = []
    for n, line in enumerate(text.splitlines(), 1):
        for m in URL.finditer(line):
            host = m.group(1).rsplit("@", 1)[-1].split(":")[0]
            if re.fullmatch(r"[A-Za-z0-9.-]+", host) and not allowed_name(host):
                out.append((n, "a server name in a link"))
        for rx, what in ((SETTING, "a server name in a setting"), (TAK_PORT, "a server name with a TAK port")):
            if any(not allowed_name(m.group(1)) for m in rx.finditer(line)):
                out.append((n, what))
        if any(not allowed_address(m.group(1)) for m in IPV4.finditer(line)):
            out.append((n, "a network address"))
        if any(not made_up(m.group(1).lower()) for m in UUID_IN_LINK.finditer(line)):
            out.append((n, "what looks like a lease path"))
    if PEM.search(text):
        out.append((0, "a certificate or key"))
    return out


class PrivateDetails(unittest.TestCase):
    def test_tracked_files(self):
        files = subprocess.run(["git", "-C", ROOT, "ls-files", "-co", "--exclude-standard", "-z"],
                               capture_output=True, check=True).stdout.decode().split("\0")
        found = []
        for name in filter(None, files):
            if KEY_FILE.search(name):
                found.append(f"{name}: a certificate or key file")
                continue
            path = os.path.join(ROOT, name)
            if not os.path.isfile(path):
                continue
            with open(path, "rb") as f:
                data = f.read()
            if b"\0" in data[:8000]:
                continue                                      # binary (PDF, .miz)
            if name == "tests/test_no_private_details.py":
                continue
            found += [f"{name}:{n}: {what}" for n, what in problems(data.decode("utf-8", "replace"))]
        self.assertEqual(found, [], "\n".join(found))

    def test_the_check_itself(self):
        real = ".".join(["tak", "squadron-name", "ca"])       # built here, so this file holds no address
        address = ".".join(["8", "8", "4", "4"])
        for line in (f"tak_server = {{ host = '{real}' }}", f"rtsp://user:pw@{real}:8554/x", f"{real}:8089:ssl",
                     f"connect to {address}", "-----BEGIN PRIVATE KEY-----\n" + "A" * 48,
                     "rtsp://video.example.com/" + "-".join(["9b1c7a52", "1e2f", "4c3d", "8a9b", "0c1d2e3f4a5b"])):
            self.assertTrue(problems(line), line)
        for line in ("host = 'tak.example.com'", "tak.example.com:8089", "udp://239.2.3.1:6969",
                     "https://github.com/x", "203.0.113.7", "log.info('x')", "srt://%s:%d"):
            self.assertEqual(problems(line), [], line)


if __name__ == "__main__":
    unittest.main(verbosity=2)
