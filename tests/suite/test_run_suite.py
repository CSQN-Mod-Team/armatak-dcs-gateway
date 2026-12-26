"""The suite's own logic that needs no DCS: how the offline stage runs the
tests\\test_*.lua files and reads their result.

  python -m unittest tests\\suite\\test_run_suite.py      (from the repo folder)
"""
import argparse
import contextlib
import io
import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run_suite as S  # noqa: E402

SOCKET = 'test_hub_server_socket.lua'


class OfflineStageTest(unittest.TestCase):
    def offline(self, results):
        """stage_offline in a stand-in repo that has one tests\\<name> for every
        name in `results`; each "runs" with the (exit code, output) given there.
        -> (report rows by check id, [(command, environment)] as run, the DCS folder)"""
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        repo, dcs, out = (os.path.join(tmp.name, d) for d in ('repo', 'DCS World', 'results'))
        for d in (os.path.join(repo, 'out'), os.path.join(repo, 'tests'), os.path.join(dcs, 'bin'), out):
            os.makedirs(d)
        files = [os.path.join(repo, 'out', 'lua_host.exe'), os.path.join(repo, 'out', 'armatak_sadl.dll'),
                 os.path.join(dcs, 'bin', 'lua.dll')] + [os.path.join(repo, 'tests', n) for n in results]
        for f in files:
            open(f, 'w').close()
        ran = []

        def run(cmd, cwd=None, timeout=600, env=None):
            ran.append((cmd, env))
            return results.get(os.path.basename(cmd[1]), (0, 'OK'))

        rep = S.Report()
        with mock.patch.object(S, 'REPO', repo), mock.patch.object(S, 'run', run), \
                contextlib.redirect_stdout(io.StringIO()):
            S.stage_offline(argparse.Namespace(dcs=dcs, out=out, build=False), rep)
        return {r[1]: r for r in rep.rows}, ran, dcs

    def test_every_lua_test_is_told_the_dcs_folder(self):
        # test_hub_server_socket needs DCS's own LuaSocket. Told where DCS is, it
        # fails when LuaSocket is not there; left to guess, it skips (and a skip
        # used to count as a pass). The suite knows the folder: it says so.
        rows, ran, dcs = self.offline({'test_a.lua': (0, 'test_a: 3 passed, 0 failed'),
                                       SOCKET: (0, 'test_hub_server_socket: 11 passed, 0 failed (LuaSocket 2.0.2)')})
        lua = [(cmd, env) for cmd, env in ran if cmd[0].endswith('lua_host.exe')]
        self.assertEqual([os.path.basename(cmd[1]) for cmd, _ in lua], ['test_a.lua', SOCKET])
        for cmd, env in lua:
            self.assertIsNotNone(env, cmd)
            self.assertEqual(env.get('DCS_DIR'), dcs, cmd)
            self.assertEqual(env.get('PATH'), os.environ.get('PATH'), 'the rest of the environment is kept')
        self.assertEqual((rows['test_a.lua'][2], rows[SOCKET][2]), ('PASS', 'PASS'))
        self.assertEqual(rows[SOCKET][3], 'test_hub_server_socket: 11 passed, 0 failed (LuaSocket 2.0.2)')

    def test_the_folder_the_suite_found_wins_over_one_in_the_environment(self):
        with mock.patch.dict(os.environ, {'DCS_DIR': 'X:\\some other DCS'}):
            _, ran, dcs = self.offline({SOCKET: (0, 'test_hub_server_socket: 11 passed, 0 failed (LuaSocket 2.0.2)')})
        self.assertEqual([env.get('DCS_DIR') for cmd, env in ran if cmd[0].endswith('lua_host.exe')], [dcs])

    def test_a_test_that_skipped_has_not_passed(self):
        rows, _, _ = self.offline({'test_a.lua': (0, 'test_a: 3 passed, 0 failed'),
                                   SOCKET: (0, 'test_hub_server_socket: skipped, no LuaSocket here or in D:\\DCS World\n')})
        self.assertEqual(rows['test_a.lua'][2], 'PASS')
        self.assertEqual(rows[SOCKET][2], 'FAIL')
        self.assertIn('skipped, no LuaSocket', rows[SOCKET][3])

    def test_a_test_that_failed_is_shown_with_its_failures(self):
        rows, _, _ = self.offline({'test_a.lua': (1, 'FAIL one thing: 3\nFAIL another\ntest_a: 1 passed, 2 failed\n')})
        self.assertEqual(rows['test_a.lua'][2], 'FAIL')
        self.assertEqual(rows['test_a.lua'][3], 'test_a: 1 passed, 2 failed | FAIL one thing: 3 | FAIL another')

    def test_the_hub_tests_are_the_ones_the_readme_names_and_more(self):
        _, ran, _ = self.offline({'test_a.lua': (0, 'test_a: 3 passed, 0 failed')})
        hub = [cmd for cmd, _ in ran if 'unittest' in cmd]
        self.assertEqual(len(hub), 1, ran)
        for name in ('test_hub', 'test_tak_server', 'test_integration'):
            self.assertIn(name, hub[0])

    def test_run_gives_the_program_the_environment_it_was_handed(self):
        show = [sys.executable, '-c', 'import os; print(os.environ.get("DCS_DIR"))']
        self.assertEqual(S.run(show, env=dict(os.environ, DCS_DIR='D:\\DCS World')), (0, 'D:\\DCS World\n'))
        with mock.patch.dict(os.environ):
            os.environ.pop('DCS_DIR', None)
            self.assertEqual(S.run(show), (0, 'None\n'))


if __name__ == '__main__':
    unittest.main()
