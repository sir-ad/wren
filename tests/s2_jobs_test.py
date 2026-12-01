#!/usr/bin/env python3
"""S2 thread A tests: the background jobs' backoff and the shared run_claude, on a temporary HOME.
No network and no real claude call (a fake `claude` script stands in).

    python3 tests/s2_jobs_test.py
"""
import datetime, importlib.machinery, importlib.util, io, json, os, subprocess, sys, tempfile, time, unittest
from contextlib import redirect_stderr, redirect_stdout

ROOT = os.path.join(os.path.dirname(os.path.realpath(__file__)), "..")
RADAR = os.path.join(ROOT, "bin", "wren-radar")
COMMON = os.path.join(ROOT, "lib", "wren_common.py")
PREFLIGHT = os.path.join(ROOT, "bin", "wren-preflight")
DEBRIEF = os.path.join(ROOT, "bin", "wren-debrief")
LEARN = os.path.join(ROOT, "bin", "wren-learn")


def load_module(path, name, home):
    """Import a script with HOME pointing at `home`. wren_common is reloaded too, so the scripts see the temp HOME."""
    old = os.environ.get("HOME")
    os.environ["HOME"] = home
    sys.modules.pop("wren_common", None)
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


FAKE_CLAUDE = """#!/bin/sh
# Stands in for ~/.local/bin/claude: records how it was called, answers as $HOME/fake-mode says.
echo run >> "$HOME/calls.txt"
printf '%s\\n' "$@" > "$HOME/argv.txt"
cat > "$HOME/stdin.txt"
env > "$HOME/env.txt"
pwd > "$HOME/cwd.txt"
case "$(cat "$HOME/fake-mode")" in
  ok)      echo '{"type":"result","is_error":false,"result":"{\\"ok\\": true}","num_turns":3,"total_cost_usd":0.0421,"usage":{"input_tokens":12,"cache_creation_input_tokens":3400,"cache_read_input_tokens":560,"output_tokens":88}}' ;;
  auth)    echo '{"type":"result","is_error":true,"result":"Failed to authenticate: OAuth session expired. Please run /login","num_turns":0,"total_cost_usd":0}' ;;
  limit)   echo '{"type":"result","is_error":true,"result":"5-hour limit reached - resets 3pm","num_turns":0,"total_cost_usd":0}' ;;
  network) echo "getaddrinfo ENOTFOUND api.anthropic.com" >&2; exit 1 ;;
  budget)  echo '{"type":"result","subtype":"error_max_budget_usd","is_error":true,"num_turns":4,"total_cost_usd":0.41,"usage":{"input_tokens":5,"cache_creation_input_tokens":9000,"cache_read_input_tokens":0,"output_tokens":40}}' ;;
  hang)    sleep 30 ;;
  warn)    echo "MCP server atlassian: connect ECONNREFUSED 127.0.0.1:1 (401 from connector)" >&2; exit 1 ;;
  nulljson) echo '{"type":"result","is_error":false,"result":"fine","num_turns":1,"total_cost_usd":null,"usage":{"output_tokens":1}}' ;;
esac
"""


def install_fake_claude(home, mode):
    """A fake claude at the path run_claude uses under this HOME (~/.local/bin/claude)."""
    path = os.path.join(home, ".local", "bin", "claude")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(FAKE_CLAUDE)
    os.chmod(path, 0o700)
    set_mode(home, mode)


def set_mode(home, mode):
    with open(os.path.join(home, "fake-mode"), "w") as f:
        f.write(mode)


def read_file(home, name):
    with open(os.path.join(home, name)) as f:
        return f.read()


WEDNESDAY_10AM = datetime.datetime(2026, 12, 2, 10, 0).astimezone()


class RadarBackoffCase(unittest.TestCase):
    """Audit F01: a failing scan or pulse must not be re-spawned by the minute tick."""

    def setUp(self):
        self.home = tempfile.mkdtemp(prefix="wren-s2-")
        # There's no built-in competitor list, so the weekly pulse has work only when the user named some.
        os.makedirs(os.path.join(self.home, ".wren"), exist_ok=True)
        with open(os.path.join(self.home, ".wren", "competitors.txt"), "w") as f:
            f.write("Globex\nInitech\n")
        self.r = load_module(RADAR, "wren_radar_t", self.home)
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


class RunClaudeCase(unittest.TestCase):
    """wren_common.run_claude against a fake claude: flags, error classes, health and cost files."""

    TOOLS = ["mcp__claude_ai_Microsoft_365__outlook_calendar_search", "WebSearch"]

    def setUp(self):
        self.home = tempfile.mkdtemp(prefix="wren-s2-")
        self.c = load_module(COMMON, "wren_common_t", self.home)
        install_fake_claude(self.home, "ok")
        self.health = os.path.join(self.home, ".wren", "state", "claude-health.json")
        self.cost = os.path.join(self.home, ".wren", "state", "claude-cost.jsonl")
        os.makedirs(os.path.join(self.home, ".wren", "workspace"))
        self.settings = os.path.join(self.home, ".wren", "workspace", "voice-settings.json")
        with open(self.settings, "w") as f:
            f.write("{}")

    def run_job(self, job="prep", **kw):
        return self.c.run_claude("the prompt", "haiku", self.TOOLS, job, **kw)

    def argv(self):
        return read_file(self.home, "argv.txt").split("\n")[:-1]

    def flag(self, name):
        a = self.argv()
        return a[a.index(name) + 1]

    def test_ok_runs_locked_down_and_writes_health_and_cost(self):
        meta = {}
        self.assertEqual(self.run_job(meta=meta, log_fn=lambda m: None), '{"ok": true}')
        self.assertEqual(meta["num_turns"], 3)
        self.assertEqual(read_file(self.home, "stdin.txt"), "the prompt")        # prompt on stdin, not in argv
        self.assertNotIn("the prompt", self.argv())
        self.assertEqual(self.flag("--setting-sources"), "")
        self.assertEqual(self.flag("--settings"), self.settings)
        self.assertEqual(self.flag("--tools"), "WebSearch,ToolSearch")           # built-ins only, plus ToolSearch
        self.assertEqual(self.flag("--allowedTools"), ",".join(self.TOOLS))
        self.assertIn("--no-session-persistence", self.argv())
        self.assertEqual(self.flag("--model"), "haiku")
        self.assertEqual(os.path.realpath(read_file(self.home, "cwd.txt").strip()),
                         os.path.realpath(os.path.join(self.home, ".wren", "work")))
        self.assertIn("WREN_INTERNAL=1", read_file(self.home, "env.txt"))
        self.assertNotIn("CLAUDE_CODE_PROMPT_CACHE_TTL", read_file(self.home, "env.txt"))
        h = json.load(open(self.health))
        self.assertTrue(h["jobs"]["prep"]["last_ok"])
        self.assertIsNone(h["jobs"]["prep"]["error_class"])
        row = json.loads(read_file(self.home, ".wren/state/claude-cost.jsonl"))
        self.assertEqual({k: row[k] for k in ("job", "model", "in", "cw", "cr", "out", "usd", "turns")},
                         {"job": "prep", "model": "haiku", "in": 12, "cw": 3400, "cr": 560, "out": 88,
                          "usd": 0.0421, "turns": 3})

    def test_tools_off_means_no_builtins_and_no_toolsearch(self):
        self.c.run_claude("p", "haiku", [], "approve", log_fn=lambda m: None)
        self.assertEqual(self.flag("--tools"), "")
        self.assertEqual(self.flag("--allowedTools"), "")

    def test_budget_flag_per_job_and_override(self):
        for job, usd in (("agenda", "0.05"), ("prep", "0.40"), ("scan", "0.40"), ("pulse", "0.80"),
                         ("debrief", "0.50"), ("approve", "0.15"), ("learn", "2.00")):
            self.run_job(job, log_fn=lambda m: None)
            self.assertEqual(self.flag("--max-budget-usd"), usd, job)
        self.run_job("prep", budget=1.234, log_fn=lambda m: None)
        self.assertEqual(self.flag("--max-budget-usd"), "1.23")

    def test_no_voice_settings_file_means_no_settings_flag(self):
        os.remove(self.settings)
        self.c.voice_settings_path = lambda: None
        self.run_job(log_fn=lambda m: None)
        self.assertNotIn("--settings", self.argv())

    def expect_failure(self, mode, error_class):
        set_mode(self.home, mode)
        with self.assertRaises(self.c.ClaudeError) as cm:
            self.run_job("scan")
        self.assertEqual(cm.exception.error_class, error_class)
        return json.load(open(self.health))

    def test_auth_blocks_every_job(self):
        h = self.expect_failure("auth", "auth")
        self.assertEqual(h["error_class"], "auth")
        self.assertEqual(h["jobs"]["scan"]["error_class"], "auth")
        self.assertTrue(self.c.claude_blocked("prep"))                           # another job is blocked too
        self.assertEqual(self.c.claude_blocked("prep")["error_class"], "auth")

    def test_limit_blocks_every_job_for_longer_than_auth(self):
        h = self.expect_failure("limit", "limit")
        self.assertEqual(h["error_class"], "limit")
        left = self.c.parse_dt(h["blocked_until"]) - datetime.datetime.now().astimezone()
        self.assertGreater(left, datetime.timedelta(minutes=90))

    def test_network_blocks_every_job(self):
        h = self.expect_failure("network", "network")
        self.assertEqual(h["error_class"], "network")

    def test_timeout_blocks_only_that_job(self):
        set_mode(self.home, "hang")
        t0 = time.time()
        with self.assertRaises(self.c.ClaudeError) as cm:
            self.run_job("scan", timeout=1)
        self.assertLess(time.time() - t0, 8, "the wall-clock deadline must kill the hung run")
        self.assertEqual(cm.exception.error_class, "timeout")
        self.assertTrue(self.c.claude_blocked("scan"))
        self.assertIsNone(self.c.claude_blocked("prep"))

    def test_budget_exceeded_is_other_but_still_costed(self):
        h = self.expect_failure("budget", "other")
        self.assertIsNone(h.get("blocked_until"))
        self.assertIsNone(self.c.claude_blocked("scan"))
        self.assertEqual(json.loads(read_file(self.home, ".wren/state/claude-cost.jsonl"))["usd"], 0.41)

    def test_a_connector_warning_does_not_block_every_job(self):
        h = self.expect_failure("warn", "other")
        self.assertIsNone(h.get("blocked_until"))
        self.assertIsNone(self.c.claude_blocked("prep"))

    def test_tools_off_adds_strict_mcp_config_and_rules_are_stripped_from_tools(self):
        self.c.run_claude("p", "haiku", [], "approve", log_fn=lambda m: None)
        self.assertIn("--strict-mcp-config", self.argv())
        self.c.run_claude("p", "haiku", ["WebFetch(domain:x.com)", "WebSearch"], "pulse", log_fn=lambda m: None)
        self.assertEqual(self.flag("--tools"), "WebFetch,WebSearch,ToolSearch")
        self.assertNotIn("--strict-mcp-config", self.argv())

    def test_a_null_cost_or_a_malformed_health_file_does_not_lose_the_reply(self):
        set_mode(self.home, "nulljson")
        os.makedirs(os.path.dirname(self.health), exist_ok=True)
        with open(self.health, "w") as f:
            f.write("[1, 2]")
        self.assertEqual(self.run_job(log_fn=lambda m: None), "fine")
        self.assertIsNone(self.c.claude_blocked("prep"))

    def test_run_deadline_kills_the_process_group_when_the_caller_is_interrupted(self):
        marker = os.path.join(self.home, "child.pid")
        script = "import os, time; open(%r, 'w').write(str(os.getpid())); time.sleep(60)" % marker
        real = self.c.subprocess.Popen.communicate

        def interrupted(popen, *a, **kw):
            for _ in range(60):                      # let the child start and write its pid first
                if os.path.exists(marker) and read_file(self.home, "child.pid"):
                    break
                time.sleep(0.05)
            raise KeyboardInterrupt
        self.c.subprocess.Popen.communicate = interrupted
        try:
            with self.assertRaises(KeyboardInterrupt):
                self.c.run_deadline([sys.executable, "-c", script], 30, input="")
        finally:
            self.c.subprocess.Popen.communicate = real
        pid = int(read_file(self.home, "child.pid"))
        stat = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
        self.assertEqual(stat, "", "the child must be dead and reaped")

    def test_a_success_lifts_the_block(self):
        self.expect_failure("auth", "auth")
        set_mode(self.home, "ok")
        self.run_job("prep", log_fn=lambda m: None)
        self.assertIsNone(self.c.claude_blocked("scan"))
        self.assertIsNone(self.c.claude_blocked("prep"))

    def test_an_expired_block_does_not_block(self):
        self.c.write_json(self.health, {"error_class": "auth", "blocked_until": "2020-01-01T00:00:00+00:00", "jobs": {}})
        self.assertIsNone(self.c.claude_blocked("prep"))


def block_claude(home, job="agenda", error_class="auth", minutes=30):
    until = (datetime.datetime.now().astimezone() + datetime.timedelta(minutes=minutes)).isoformat(timespec="seconds")
    path = os.path.join(home, ".wren", "state", "claude-health.json")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        json.dump({"error_class": error_class, "blocked_until": until,
                   "jobs": {job: {"error_class": error_class, "blocked_until": until}}}, f)


def calls(home):
    try:
        return len(read_file(home, "calls.txt").split())
    except OSError:
        return 0


class PreflightOutageCase(unittest.TestCase):
    """Audit F02: with the login expired, a day of minute ticks costs one spawn and one log line per backoff window."""

    def setUp(self):
        self.home = tempfile.mkdtemp(prefix="wren-s2-")
        self.p = load_module(PREFLIGHT, "wren_preflight_t", self.home)
        install_fake_claude(self.home, "auth")
        self.clock = datetime.datetime(2026, 12, 2, 10, 0).astimezone()
        self.p.now_local = lambda: self.clock
        self.p.user_active = lambda: True
        self.spawned = []
        self.p.spawn = self.spawned.append
        self.p.radar_if_due = lambda: None
        self.p.card = lambda *a: None
        os.makedirs(self.p.DIR, exist_ok=True)

    def log_lines(self):
        try:
            return read_file(self.home, ".wren/preflight/preflight.log").strip().split("\n")
        except OSError:
            return []

    def put_agenda(self, minutes_from_now):
        s = self.clock + datetime.timedelta(minutes=minutes_from_now)
        self.p.write_json(self.p.AGENDA, {
            "date": self.clock.date().isoformat(), "fetched_at": (self.clock - datetime.timedelta(minutes=5)).isoformat(),
            "meetings": [{"id": "evt-1", "title": "Roadmap sync", "start": s.isoformat(),
                          "end": (s + datetime.timedelta(minutes=30)).isoformat(), "attendees": []}]})

    def test_an_hour_of_ticks_spawns_claude_once_and_logs_one_line(self):
        for minute in range(60):
            self.p.tick()
            self.clock += datetime.timedelta(minutes=1)
        self.assertEqual(calls(self.home), 1, "the auth block keeps the other 59 ticks away from claude")
        lines = self.log_lines()
        self.assertEqual(len(lines), 1, lines)
        self.assertIn("paused until", lines[0])
        self.assertNotIn("Traceback", lines[0])

    def test_one_more_try_and_one_more_line_when_the_window_ends(self):
        self.p.tick()
        block_claude(self.home, minutes=-1)            # the 30 min window has passed
        self.clock += datetime.timedelta(minutes=31)
        for minute in range(10):
            self.p.tick()
            self.clock += datetime.timedelta(minutes=1)
        self.assertEqual(calls(self.home), 2)
        self.assertEqual(len(self.log_lines()), 2)

    def test_agenda_serves_todays_cached_meetings_while_blocked(self):
        self.put_agenda(120)
        a = read_json_file(self.p.AGENDA)
        a["fetched_at"] = (self.clock - datetime.timedelta(hours=3)).isoformat()   # stale: would normally refetch
        self.p.write_json(self.p.AGENDA, a)
        block_claude(self.home)
        self.assertEqual([m["title"] for m in self.p.agenda()], ["Roadmap sync"])
        self.assertEqual(calls(self.home), 0)
        self.assertEqual(self.log_lines(), [])

    def test_prep_is_marked_done_only_after_it_succeeds(self):
        self.put_agenda(5)
        self.p.tick()
        self.assertEqual(len(self.spawned), 1)         # tick starts the prep child...
        self.assertEqual(self.p.read_json(self.p.PREPPED, {}), {})   # ...but does not mark it done
        self.clock += datetime.timedelta(minutes=1)
        self.p.tick()
        self.assertEqual(len(self.spawned), 1, "no second prep beside a run that may still be going")
        self.p.mark_prepped("evt-1")                   # what the _prep child does after success
        self.clock += datetime.timedelta(minutes=10)
        self.p.tick()
        self.assertEqual(len(self.spawned), 1, "prepped meetings aren't prepped again")

    def test_a_failed_prep_is_retried_once_then_left_alone(self):
        self.put_agenda(14)
        for minute in range(16):
            self.p.tick()
            self.clock += datetime.timedelta(minutes=1)
        self.assertEqual(len(self.spawned), 2, "two tries (8 min apart) inside the window, no more")

    def test_no_prep_while_claude_is_blocked(self):
        self.put_agenda(5)
        block_claude(self.home, job="prep", minutes=60)
        self.p.tick()
        self.assertEqual(self.spawned, [])

    def test_giving_up_names_the_outage_not_missing_notes(self):
        end = self.clock - datetime.timedelta(minutes=100)
        meeting = {"id": "evt-2", "title": "Design review", "start": (end - datetime.timedelta(minutes=30)).isoformat(),
                   "end": end.isoformat()}
        self.p.write_json(self.p.DEBRIEFED, {"evt-2": {"tries": 3, "last_try": self.clock.isoformat()}})
        os.makedirs(os.path.join(self.home, ".wren", "state"))
        with open(os.path.join(self.home, ".wren", "state", "claude-health.json"), "w") as f:
            json.dump({"jobs": {"debrief": {"error_class": "limit"}}}, f)
        self.p.debrief_after_meetings([meeting], self.clock)
        self.assertIn("Claude failed (limit)", self.log_lines()[-1])
        self.assertNotIn("no Meetily notes", self.log_lines()[-1])

    def test_status_wording_and_refresh_note(self):
        self.put_agenda(60)
        self.assertEqual(self.p.refresh_note(read_json_file(self.p.AGENDA)), "")
        a = read_json_file(self.p.AGENDA)
        a["date"] = "2026-11-28"
        a["fetched_at"] = (self.clock - datetime.timedelta(days=4)).isoformat()
        self.assertEqual(self.p.refresh_note(a), "Couldn't refresh the calendar. Last fetched 4 days ago.")
        a = read_json_file(self.p.AGENDA)
        a["last_failure"] = self.clock.isoformat()
        self.assertIn("Couldn't refresh the calendar. Last fetched 5 min ago.", self.p.refresh_note(a))


def read_json_file(path):
    with open(path) as f:
        return json.load(f)


class RadarNoCompetitorsCase(unittest.TestCase):
    def test_no_competitors_means_scan_not_pulse(self):
        home = tempfile.mkdtemp(prefix="wren-s2-")
        r = load_module(RADAR, "wren_radar_t4", home)
        r.now = lambda: WEDNESDAY_10AM
        r.user_active = lambda: True
        r.in_meeting = lambda: False
        self.assertEqual(r.due(), "scan")     # the weekly pulse would never run, so it must not starve the scan


class OtherJobsOutageCase(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.mkdtemp(prefix="wren-s2-")
        install_fake_claude(self.home, "auth")
        os.makedirs(os.path.join(self.home, ".wren"), exist_ok=True)
        with open(os.path.join(self.home, ".wren", "competitors.txt"), "w") as f:
            f.write("Globex\n")

    def test_radar_due_is_quiet_while_claude_is_blocked(self):
        r = load_module(RADAR, "wren_radar_t2", self.home)
        r.now = lambda: WEDNESDAY_10AM
        r.user_active = lambda: True
        self.assertEqual(r.due(), "pulse")
        block_claude(self.home, job="scan")
        self.assertEqual(r.due(), "")

    def test_radar_show_admits_a_stale_scan(self):
        r = load_module(RADAR, "wren_radar_t3", self.home)
        r.write_json(r.RADAR, {"items": [], "last_scan": (datetime.datetime.now().astimezone()
                                                           - datetime.timedelta(days=3)).isoformat()})
        buf = io.StringIO()
        with redirect_stdout(buf):
            r.show(False)
        self.assertEqual(buf.getvalue().strip(), "Radar is clear, but the last scan was 3 days ago.")

    def test_debrief_main_logs_one_line_and_returns_1_instead_of_a_traceback(self):
        d = load_module(DEBRIEF, "wren_debrief_t", self.home)
        def boom(argv):
            raise d.J.ClaudeError("claude error: Failed to authenticate", "auth")
        d.run_cli = boom
        sys.argv = ["wren-debrief", "approve", "x"]
        with redirect_stderr(io.StringIO()) as err:
            self.assertEqual(d.main(), 1)
        self.assertEqual(err.getvalue().strip(), "wren-debrief: claude error: Failed to authenticate")
        log = read_file(self.home, ".wren/wren.log").strip().split("\n")
        self.assertEqual(len(log), 1)
        self.assertIn("debrief approve failed: claude error: Failed to authenticate", log[0])

    def test_debrief_run_skips_without_spawning_while_blocked(self):
        d = load_module(DEBRIEF, "wren_debrief_t2", self.home)
        d.notes_for = lambda m: "NOTES"
        block_claude(self.home, job="debrief")
        meeting = {"id": "evt-9", "title": "X", "start": "2026-12-02T09:00:00+00:00", "end": "2026-12-02T09:30:00+00:00"}
        self.assertEqual(d.run_cli(["run", json.dumps(meeting)]), 3)
        self.assertEqual(calls(self.home), 0)

    def test_learn_run_skips_quietly_while_blocked(self):
        l = load_module(LEARN, "wren_learn_t", self.home)
        l.due = lambda: True
        block_claude(self.home, job="learn")
        l.run()
        self.assertEqual(calls(self.home), 0)
        self.assertFalse(os.path.exists(l.ATTEMPT), "a skipped run must not burn the 6 h attempt stamp")


if __name__ == "__main__":
    unittest.main()
