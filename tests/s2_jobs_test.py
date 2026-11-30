#!/usr/bin/env python3
"""S2 thread A tests: the background jobs' backoff and the shared run_claude, on a temporary HOME.
No network and no real claude call (a fake `claude` script stands in).

    python3 tests/s2_jobs_test.py
"""
import datetime, importlib.machinery, importlib.util, os, sys, tempfile, unittest

ROOT = os.path.join(os.path.dirname(os.path.realpath(__file__)), "..")
RADAR = os.path.join(ROOT, "bin", "jarvis-radar")
COMMON = os.path.join(ROOT, "lib", "jarvis_common.py")


def load_module(path, name, home):
    """Import a script with HOME pointing at `home`. jarvis_common is reloaded too, so the scripts see the temp HOME."""
    old = os.environ.get("HOME")
    os.environ["HOME"] = home
    sys.modules.pop("jarvis_common", None)
    sys.path.insert(0, os.path.join(ROOT, "lib"))
    try:
        loader = importlib.machinery.SourceFileLoader(name, path)
        spec = importlib.util.spec_from_loader(name, loader)
        mod = importlib.util.module_from_spec(spec)
        loader.exec_module(mod)
        return mod
    finally:
        sys.path.remove(os.path.join(ROOT, "lib"))
        if old is None:
            os.environ.pop("HOME", None)
        else:
            os.environ["HOME"] = old


WEDNESDAY_10AM = datetime.datetime(2026, 12, 2, 10, 0).astimezone()


class RadarBackoffCase(unittest.TestCase):
    """Audit F01: a failing scan or pulse must not be re-spawned by the minute tick."""

    def setUp(self):
        self.home = tempfile.mkdtemp(prefix="jarvis-s2-")
        self.r = load_module(RADAR, "jarvis_radar_t", self.home)
        self.clock = WEDNESDAY_10AM
        self.r.now = lambda: self.clock
        self.r.user_active = lambda: True
        self.spawns = []
        self.error = RuntimeError("claude error: Failed to authenticate: OAuth session expired")

    def fake_claude(self, prompt, *a, **kw):
        self.spawns.append(kw.get("job"))
        if self.error:
            raise self.error
        return '{"items": [], "resolved": []}'

    def tick(self):
        """What the preflight minute tick does: ask due(), run what it names."""
        job = self.r.due()
        if job:
            self.r.with_lock(self.r.pulse if job == "pulse" else self.r.scan)
        return job

    def test_100_ticks_after_a_failure_spawn_nothing(self):
        self.r.run_claude = self.fake_claude
        self.assertEqual(self.tick(), "pulse")          # first tick: pulse is overdue, it fails (auth)
        self.assertEqual(len(self.spawns), 1)
        before = len(self.spawns)
        for minute in range(100):
            self.clock += datetime.timedelta(minutes=1)
            self.assertEqual(self.tick(), "")
        self.assertEqual(len(self.spawns), before, "no run may start while backing off")

    def test_auth_failure_blocks_both_jobs_for_six_hours(self):
        self.r.run_claude = self.fake_claude
        self.tick()
        self.assertEqual(self.r.due(), "")
        self.clock += datetime.timedelta(hours=5, minutes=59)
        self.assertEqual(self.r.due(), "")
        self.clock += datetime.timedelta(minutes=2)
        self.assertEqual(self.r.due(), "pulse")

    def test_ordinary_failure_backs_off_one_hour_for_that_job_only(self):
        self.error = RuntimeError("claude exited 1: connector timed out")
        self.r.run_claude = self.fake_claude
        self.assertEqual(self.tick(), "pulse")
        self.assertEqual(self.r.due(), "scan")          # the other job isn't punished for pulse's failure
        self.clock += datetime.timedelta(minutes=61)
        self.assertEqual(self.r.due(), "pulse")

    def test_three_failures_switch_the_job_off_for_the_day(self):
        self.error = RuntimeError("claude exited 1: connector timed out")
        self.r.run_claude = self.fake_claude
        for _ in range(3):
            self.assertEqual(self.r.due(), "pulse")
            self.r.with_lock(self.r.pulse)
            self.clock += datetime.timedelta(minutes=61)
        self.assertEqual(self.r.due(), "scan")          # pulse is off for the day
        self.clock = WEDNESDAY_10AM + datetime.timedelta(days=1)
        self.assertEqual(self.r.due(), "pulse")         # tomorrow it may try again

    def test_success_clears_the_backoff(self):
        self.error = RuntimeError("claude exited 1: connector timed out")
        self.r.run_claude = self.fake_claude
        self.r.with_lock(self.r.scan)
        self.assertTrue(self.r.blocked(self.r.load(), "scan"))
        self.error = None
        self.clock += datetime.timedelta(minutes=61)
        self.r.with_lock(self.r.scan)
        self.assertFalse(self.r.blocked(self.r.load(), "scan"))
        self.assertEqual(self.r.load()["backoff"].get("scan"), None)


if __name__ == "__main__":
    unittest.main()
