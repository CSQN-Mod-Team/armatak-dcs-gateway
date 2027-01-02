"""DCS Video Downlink's TLS stream (src\\tak_stream.cpp) against a stand-in TAK
Server on this PC. Windows, after build.cmd; needs openssl (Git's will do).

    python tests\\test_tak_stream.py

lua_host.exe needs DCS's bin\\lua.dll in out\\ (README.md, Tests) or on PATH.

Makes its own CA and certificates in a temp folder. Listens on 127.0.0.1 only.
"""
import ctypes
import os
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HOST = os.path.join(ROOT, "out", "lua_host.exe")
PASSWORD = "test-password"

if os.name == "nt":  # lua_host.exe inherits this: a failed start returns, with no box waiting for a click
    ctypes.windll.kernel32.SetErrorMode(0x0001 | 0x0002 | 0x8000)


def lua_dll():
    folders = [os.path.dirname(HOST), *os.environ.get("PATH", "").split(os.pathsep)]
    return any(os.path.isfile(os.path.join(f, "lua.dll")) for f in folders if f)


def openssl():
    found = shutil.which("openssl")
    git = shutil.which("git")
    if not found and git:
        p = os.path.join(os.path.dirname(os.path.dirname(git)), "usr", "bin", "openssl.exe")
        found = p if os.path.isfile(p) else None
    return found


def run_ssl(folder, *args):
    subprocess.run([openssl(), *args], cwd=folder, check=True, capture_output=True)


def make_ca(folder, name):
    run_ssl(folder, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj", f"/CN={name}",
            "-addext", "basicConstraints=critical,CA:TRUE", "-keyout", f"{name}.key", "-out", f"{name}.pem")


def make_cert(folder, ca, name, use, san=None):
    with open(os.path.join(folder, f"{name}.ext"), "w") as f:
        f.write(f"extendedKeyUsage={use}\n" + (f"subjectAltName={san}\n" if san else ""))
    run_ssl(folder, "req", "-newkey", "rsa:2048", "-nodes", "-subj", f"/CN={name}",
            "-keyout", f"{name}.key", "-out", f"{name}.csr")
    run_ssl(folder, "x509", "-req", "-in", f"{name}.csr", "-CA", f"{ca}.pem", "-CAkey", f"{ca}.key",
            "-CAcreateserial", "-days", "2", "-extfile", f"{name}.ext", "-out", f"{name}.pem")


class Server:
    """Asks for a client certificate signed by the CA, keeps what it is sent."""

    def __init__(self, folder, drop_first=False, cert="server"):
        self.ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.ctx.load_cert_chain(os.path.join(folder, cert + ".pem"), os.path.join(folder, cert + ".key"))
        self.ctx.load_verify_locations(os.path.join(folder, "ca.pem"))
        self.ctx.verify_mode = ssl.CERT_REQUIRED
        self.sock = socket.create_server(("127.0.0.1", 0))
        self.port = self.sock.getsockname()[1]
        self.data, self.clients, self.drop_first = b"", [], drop_first
        threading.Thread(target=self.serve, daemon=True).start()

    def serve(self):
        while True:
            try:
                raw, _ = self.sock.accept()
            except OSError:
                return
            try:
                with self.ctx.wrap_socket(raw, server_side=True) as s:
                    self.clients.append(dict(x[0] for x in s.getpeercert()["subject"])["commonName"])
                    s.sendall(b'<event uid="from-server"/>' * 500)   # the DLL must take and drop this
                    while True:
                        got = s.recv(4096)
                        if not got:
                            break
                        self.data += got
                        if self.drop_first and len(self.clients) == 1:
                            break
            except (OSError, ssl.SSLError):
                pass

    def close(self):
        self.sock.close()


@unittest.skipUnless(os.name == "nt" and os.path.isfile(HOST) and openssl(), "Windows, after build.cmd, with openssl")
class TakStreamTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not lua_dll():
            raise RuntimeError("no lua.dll: copy DCS's bin\\lua.dll into out\\")
        cls.dir = tempfile.mkdtemp()
        make_ca(cls.dir, "ca")
        make_ca(cls.dir, "other-ca")
        make_cert(cls.dir, "ca", "server", "serverAuth", "DNS:localhost,IP:127.0.0.1")
        make_cert(cls.dir, "ca", "pilot", "clientAuth")
        # signed by the CA and with the right name, but a client's certificate
        make_cert(cls.dir, "ca", "impostor", "clientAuth", "DNS:localhost,IP:127.0.0.1")
        run_ssl(cls.dir, "pkcs12", "-export", "-inkey", "pilot.key", "-in", "pilot.pem", "-certfile", "ca.pem",
                "-out", "client.p12", "-passout", f"pass:{PASSWORD}")
        run_ssl(cls.dir, "pkcs12", "-export", "-nokeys", "-in", "ca.pem", "-out", "truststore.p12",
                "-passout", f"pass:{PASSWORD}")

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.dir, ignore_errors=True)

    def drive(self, server, name="localhost", password=PASSWORD, ca="truststore.p12", seconds=4):
        log = os.path.join(self.dir, "dll.log")
        r = subprocess.run([HOST, os.path.join(ROOT, "tests", "test_tak_stream_driver.lua"), ROOT, "127.0.0.1",
                            str(server.port), os.path.join(self.dir, "client.p12"), password,
                            os.path.join(self.dir, ca), PASSWORD, name, str(seconds), log],
                           capture_output=True, text=True, timeout=seconds + 30)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("DONE", r.stdout, r.stdout + r.stderr)
        if os.path.isfile(log):
            with open(log, errors="replace") as f:
                text = f.read()
            self.assertNotIn(PASSWORD, text)
            self.assertNotIn("127.0.0.1", text)
        return r.stdout

    def server(self, **kw):
        s = Server(self.dir, **kw)
        self.addCleanup(s.close)
        return s

    def test_sends_with_the_pilot_certificate(self):
        s = self.server()
        out = self.drive(s)
        self.assertIn("STATE open", out)
        self.assertEqual(s.clients, ["pilot"])
        self.assertGreater(s.data.count(b'uid="DCS-test"'), 5)

    def test_pem_ca_and_no_name_check(self):
        s = self.server()
        self.assertIn("STATE open", self.drive(s, name="-", ca="ca.pem"))
        self.assertTrue(s.data)

    def test_wrong_name_sends_nothing(self):
        s = self.server()
        out = self.drive(s, name="takserver")
        self.assertIn("another name", out)
        self.assertNotIn("STATE open", out)
        self.assertEqual(s.data, b"")

    def test_client_certificate_is_not_a_server(self):
        s = self.server(cert="impostor")
        out = self.drive(s)
        self.assertIn("not one for a server", out)
        self.assertNotIn("STATE open", out)
        self.assertEqual(s.data, b"")

    def test_wrong_ca_sends_nothing(self):
        s = self.server()
        out = self.drive(s, ca="other-ca.pem")
        self.assertIn("not signed by your CA", out)
        self.assertEqual(s.data, b"")

    def test_wrong_password(self):
        s = self.server()
        out = self.drive(s, password="wrong")
        self.assertIn("STATE off cannot open the client certificate", out)
        self.assertEqual(s.clients, [])

    def test_connects_again(self):
        s = self.server(drop_first=True)
        out = self.drive(s, seconds=8)
        self.assertIn("STATE retrying", out)
        self.assertGreater(len(s.clients), 1)

    def test_nothing_listening(self):
        s = self.server()
        s.close()
        self.assertIn("cannot reach the server", self.drive(s, seconds=6))


if __name__ == "__main__":
    unittest.main(verbosity=2)
