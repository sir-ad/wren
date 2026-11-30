#!/usr/bin/env python3
"""S2 memory tests (v8 thread B): the dream's clock, the fact gate, remember/forget, private mode.
Temporary HOME, no network, no claude call.

    python3 tests/s2_memory_test.py
"""
import datetime, importlib.machinery, importlib.util, io, json, os, sys, tempfile, unittest
from contextlib import redirect_stdout

ROOT = os.path.join(os.path.dirname(os.path.realpath(__file__)), "..")
DREAM = os.path.join(ROOT, "bin", "jarvis-dream")
YESTERDAY, TODAY = "2026-11-24", "2026-11-25"


def load_module(path, name, home):
    """Import a bin/ script with HOME pointing at a temp dir (scripts read HOME at import)."""
    old = os.environ.get("HOME")
    os.environ["HOME"] = home
    try:
        loader = importlib.machinery.SourceFileLoader(name, path)
        spec = importlib.util.spec_from_loader(name, loader)
        mod = importlib.util.module_from_spec(spec)
        loader.exec_module(mod)
        return mod
    finally:
        if old is None:
            os.environ.pop("HOME", None)
        else:
            os.environ["HOME"] = old


def read_file(path):
    with open(path) as f:
        return f.read()


class TempHome(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.mkdtemp(prefix="jarvis-s2-")
        self.mem = os.path.join(self.home, ".jarvis", "memory")
        os.makedirs(self.mem)

    def write(self, name, text):
        with open(os.path.join(self.mem, name), "w") as f:
            f.write(text)


class DreamClock(TempHome):
    """B1 (audit F07): the 03:30 run must dream the day that just ended."""

    def setUp(self):
        super().setUp()
        self.d = load_module(DREAM, "jarvis_dream_s2", self.home)
        self.write("MEMORY.md", "# What Jarvis remembers\n\n- Works at Acme\n")
        self.write(YESTERDAY + ".md", "# Conversations\n\n- 09:00 [voice] Q: I prefer dark mode everywhere → A: Got it.\n")
        self.write(TODAY + ".md", "# Conversations\n\n- 01:00 [voice] Q: I prefer tea → A: Ok.\n")
        self.write("candidates.jsonl",
                   json.dumps({"t": YESTERDAY + "T09:00:00", "q": "call me Al", "a": "Sure, Al"}) + "\n"
                   + json.dumps({"t": TODAY + "T01:00:00", "q": "call me Zed", "a": "Sure, Zed"}) + "\n")
        self.plan = os.path.join(self.home, "plan.json")
        with open(self.plan, "w") as f:
            json.dump({"add": [{"fact": "Prefers dark mode everywhere", "source": "L3"},
                               {"fact": "Is called Al", "source": "C1"},
                               {"fact": "Is called Zed", "source": "C2"}]}, f)

    def at(self, hour, minute=0, day=TODAY):
        y, m, dd = map(int, day.split("-"))
        return datetime.datetime(y, m, dd, hour, minute)

    def run_main(self, now, *extra):
        """The CLI entry point with the clock fixed at `now`."""
        orig = self.d.default_date
        self.d.default_date = lambda n=None: orig(now)
        out = io.StringIO()
        try:
            with redirect_stdout(out):
                code = self.d.main(["--plan-json", self.plan, *extra])
        finally:
            self.d.default_date = orig
        self.assertEqual(code, 0)
        return out.getvalue()

    def test_before_noon_dreams_yesterday(self):
        self.assertEqual(self.d.default_date(self.at(3, 30)), YESTERDAY)
        self.assertEqual(self.d.default_date(self.at(0, 0)), YESTERDAY)
        self.assertEqual(self.d.default_date(self.at(11, 59)), YESTERDAY)

    def test_after_noon_dreams_today(self):
        self.assertEqual(self.d.default_date(self.at(12, 0)), TODAY)
        self.assertEqual(self.d.default_date(self.at(23, 59)), TODAY)

    def test_month_boundary(self):
        self.assertEqual(self.d.default_date(datetime.datetime(2026, 12, 1, 3, 30)), "2026-11-30")

    def test_run_at_0330_reads_yesterday_and_only_yesterdays_candidates(self):
        out = self.run_main(self.at(3, 30))
        text = read_file(os.path.join(self.mem, "MEMORY.md"))
        self.assertIn("Dream " + YESTERDAY, out)
        self.assertIn("Prefers dark mode everywhere", text)
        self.assertIn("Is called Al", text)                       # C1 = yesterday's candidate
        self.assertNotIn("Zed", text)                              # today's candidate is another day
        self.assertTrue(os.path.exists(os.path.join(self.mem, "dreams", YESTERDAY + ".json")))
        self.assertFalse(os.path.exists(os.path.join(self.mem, "dreams", TODAY + ".json")))

    def test_second_run_is_idempotent(self):
        self.run_main(self.at(3, 30))
        before = read_file(os.path.join(self.mem, "MEMORY.md"))
        backups = sorted(os.listdir(os.path.join(self.mem, "backups")))
        out = self.run_main(self.at(3, 45))
        self.assertIn("Already dreamed " + YESTERDAY, out)
        self.assertEqual(read_file(os.path.join(self.mem, "MEMORY.md")), before)
        self.assertEqual(sorted(os.listdir(os.path.join(self.mem, "backups"))), backups)

    def test_new_exchange_after_the_dream_is_dreamed_next_time(self):
        self.run_main(self.at(15, 0, TODAY))                       # an afternoon run dreams the partial day
        self.assertTrue(os.path.exists(os.path.join(self.mem, "dreams", TODAY + ".json")))
        with open(os.path.join(self.mem, TODAY + ".md"), "a") as f:
            f.write("- 21:00 [voice] Q: I always review PRs on Friday → A: Okay.\n")
        out = self.run_main(self.at(3, 30, "2026-11-26"))          # next night: that day again, with new lines
        self.assertIn("Dream " + TODAY, out)

    def test_undone_dream_is_not_redone_automatically(self):
        self.run_main(self.at(3, 30))
        with redirect_stdout(io.StringIO()):
            self.assertEqual(self.d.undo(YESTERDAY), 0)
        out = self.run_main(self.at(3, 50))
        self.assertIn("Already dreamed", out)
        self.assertNotIn("Is called Al", read_file(os.path.join(self.mem, "MEMORY.md")))

    def test_explicit_date_always_runs(self):
        self.run_main(self.at(3, 30))
        out = self.run_main(self.at(3, 45), "--date", YESTERDAY)
        self.assertIn("Dream " + YESTERDAY, out)

    def test_dry_run_is_never_skipped(self):
        self.run_main(self.at(3, 30))
        out = self.run_main(self.at(3, 45), "--dry-run")
        self.assertIn("dry run", out)


if __name__ == "__main__":
    unittest.main(verbosity=2)
