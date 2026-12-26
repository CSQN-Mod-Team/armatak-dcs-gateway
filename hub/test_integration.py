"""Hub + the real server-hook Lua (armatak_hub_server.lua on LuaSocket, mocked
DCS roster) + a fake pilot client + a fake ArmaTAK JTAC.

usage: python -m unittest hub/test_integration.py   (needs lua5.1, lua-socket, openssl)
"""
import asyncio
import json
import os
import shutil
import sys
import unittest

sys.path.insert(0, os.path.dirname(__file__))
import sadl_hub as H  # noqa: E402
from test_hub import HubBase, TOKEN  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def have_lua(module: str = "socket") -> bool:
    """N5: lua5.1 alone is not enough; the driver needs LuaSocket (and LuaSec for TLS)."""
    if not shutil.which("lua5.1"):
        return False
    import subprocess
    return subprocess.run(["lua5.1", "-e", f'require "{module}"'], capture_output=True).returncode == 0


@unittest.skipUnless(have_lua(), "needs lua5.1 + lua-socket")
class ServerHookIntegration(HubBase):
    async def test_real_server_hook(self):
        await self.run_server_hook(str(self.ports["server_hook"]), TOKEN, "4")

    @unittest.skipUnless(have_lua("ssl"), "needs lua-sec")
    async def test_real_server_hook_from_another_machine(self):
        self.hub.cfg["server_hook"]["remote"] = True
        url = f"wss://127.0.0.1:{self.ports['clients']}/sadl"
        await self.run_server_hook(url, TOKEN, "4", self.hub.pin)

    @unittest.skipUnless(have_lua("ssl"), "needs lua-sec")
    async def test_wrong_pin_sends_no_token(self):
        self.hub.cfg["server_hook"]["remote"] = True
        url = f"wss://127.0.0.1:{self.ports['clients']}/sadl"
        proc = await asyncio.create_subprocess_exec(
            "lua5.1", os.path.join(ROOT, "tests", "hub_server_driver.lua"), ROOT, url, TOKEN, "1", "A" * 43,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
        out, err = await asyncio.wait_for(proc.communicate(), 10)
        self.assertEqual(out, b"")
        self.assertIn(b"does not match the pin", err)
        self.assertIsNone(self.hub.server_hook)

    async def run_server_hook(self, *args):
        proc = await asyncio.create_subprocess_exec(
            "lua5.1", os.path.join(ROOT, "tests", "hub_server_driver.lua"), ROOT, *args,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
        lines = {}

        async def read_until(pred, timeout=5):
            while True:
                raw = await asyncio.wait_for(proc.stdout.readline(), timeout)
                if not raw:
                    return None
                m = json.loads(raw)
                if pred(m):
                    return m

        pair = await read_until(lambda m: "chat_to" in m)
        lines[pair["chat_to"]] = pair["line"]
        pair2 = await read_until(lambda m: "chat_to" in m)
        lines[pair2["chat_to"]] = pair2["line"]
        self.assertEqual(sorted(lines), [2, 3])          # not the server, not the second seat
        self.assertTrue(lines[2].startswith(H.PAIR_PREFIX) and lines[2].endswith("|Hog 1-1"))
        self.assertEqual(self.hub.slots[2].callsign, "Hog11")
        self.assertEqual(self.hub.slots[2].group_id, 11)

        c = await self.link({"line": lines[2]})
        self.jtac_send(self.cas("INT-1", "Hog 1-1"))
        d = await c.recv_type("deliver")
        self.assertEqual(d["msg"]["id"], "INT-1")

        # Hog 1-2 has no mod linked: F10 mark + text through the mission.
        self.jtac_send(self.cas("INT-2", "Hog 1-2"))
        fb = await read_until(lambda m: "dostring" in m)
        self.assertEqual(fb["dostring"], "mission")
        self.assertTrue(fb["compiles"], fb["code"])
        self.assertIn("Unit.getByName(\"Hog 1-2\")", fb["code"])
        self.assertIn("markToGroup", fb["code"])
        st = await self.jtac.get(type="cas_status", id="INT-2")
        self.assertEqual(st["status"], "fallback")

        # Wingman leaves halfway: the hub drops the slot.
        for _ in range(60):
            if 3 not in self.hub.slots:
                break
            await asyncio.sleep(0.1)
        self.assertNotIn(3, self.hub.slots)
        self.assertIn(2, self.hub.slots)
        await proc.wait()
        err = (await proc.stderr.read()).decode()
        self.assertIn("hub welcome", err)


if __name__ == "__main__":
    unittest.main()
