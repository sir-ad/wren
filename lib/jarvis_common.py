"""Shared helpers for the jarvis-* background jobs (preflight, radar, learn, debrief) and the CLIs."""
import fcntl, json, os, re, signal, subprocess, sys, tempfile, time
from contextlib import contextmanager
from datetime import datetime, timedelta

os.umask(0o077)  # everything Jarvis writes is private to you

HOME = os.path.expanduser("~")
JARVIS = os.path.join(HOME, ".jarvis")
STATE = os.path.join(JARVIS, "state")
CLAUDE_HEALTH = os.path.join(STATE, "claude-health.json")
CLAUDE_COST = os.path.join(STATE, "claude-cost.jsonl")
LOG = os.path.join(JARVIS, "jarvis.log")
ACTIONS = os.path.join(JARVIS, "actions.log")
CLAUDE = os.path.join(HOME, ".local", "bin", "claude")
CARD = os.path.join(HOME, ".local", "bin", "jarvis-card")
MEETILY_DB = os.path.join(HOME, "Library", "Application Support", "com.meetily.ai", "meeting_minutes.sqlite")

ATL = "mcp__claude_ai_Atlassian_MCP__"   # v2 connector; the older "Atlassian" one returns 403 here
M365 = "mcp__claude_ai_Microsoft_365__"
READ_TOOLS = [
    M365 + "outlook_calendar_search", M365 + "search_people", M365 + "outlook_email_search",
    M365 + "chat_message_search", M365 + "sharepoint_search",
    ATL + "getAccessibleAtlassianResources", ATL + "atlassianUserInfo", ATL + "searchJiraIssuesUsingJql",
    ATL + "searchConfluence", ATL + "search", ATL + "getJiraIssue", ATL + "getConfluenceContent",
]


def log(msg, path=LOG):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    line = f"{datetime.now().strftime('%Y-%m-%d %H:%M:%S')}  {msg}"
    with open(path, "a") as f:
        f.write(line + "\n")
    if sys.stdout.isatty():
        print(line)


def audit(event, **fields):
    """Append-only record of every action Jarvis takes on your behalf."""
    os.makedirs(JARVIS, exist_ok=True)
    rec = {"at": datetime.now().astimezone().isoformat(timespec="seconds"), "event": event, **fields}
    with open(ACTIONS, "a") as f:
        f.write(json.dumps(rec, ensure_ascii=False) + "\n")


def read_json(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except (FileNotFoundError, json.JSONDecodeError):
        return default


def write_json(path, data):
    d = os.path.dirname(path)
    os.makedirs(d, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=d, prefix=".tmp.")  # unique temp: concurrent writers can't collide
    with os.fdopen(fd, "w") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
    os.replace(tmp, path)


@contextmanager
def file_lock(name):
    """Exclusive lock shared by every Jarvis process (e.g. 'debrief', 'cards')."""
    os.makedirs(JARVIS, exist_ok=True)
    with open(os.path.join(JARVIS, f".{name}.lock"), "w") as lf:
        fcntl.flock(lf, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(lf, fcntl.LOCK_UN)


def host_ok(url, suffixes):
    from urllib.parse import urlsplit
    try:
        p = urlsplit(str(url))
    except ValueError:
        return False
    h = (p.hostname or "").lower()
    return p.scheme == "https" and any(h == s or h.endswith("." + s) for s in suffixes)


def now_local():
    return datetime.now().astimezone()


def parse_dt(s):
    if not s:
        return None
    s = str(s).strip().replace("Z", "+00:00")
    # Python 3.9 accepts only 3 or 6 fractional digits; Outlook sends 7.
    s = re.sub(r"\.(\d{1,6})\d*", lambda mm: "." + mm.group(1).ljust(6, "0"), s, count=1)
    try:
        d = datetime.fromisoformat(s)
    except ValueError:
        return None
    if d.tzinfo is None:
        d = d.astimezone()
    return d


def extract_json(text, opener):
    closer = "]" if opener == "[" else "}"
    m = re.search(r"```(?:json)?\s*(.*?)```", text, re.S)
    if m:
        text = m.group(1)
    a, b = text.find(opener), text.rfind(closer)
    if a < 0 or b <= a:
        raise ValueError("no JSON found in reply")
    return json.loads(text[a:b + 1])


def ago(when, now=None):
    """'5 min ago', '3 h ago', '2 days ago' for an ISO time (or datetime); 'never' when there is none."""
    d = when if isinstance(when, datetime) else parse_dt(when)
    if not d:
        return "never"
    secs = max(0, ((now or datetime.now().astimezone()) - d).total_seconds())
    if secs < 90:
        return "just now"
    if secs < 5400:
        return f"{int(secs // 60)} min ago"
    if secs < 129600:
        return f"{int(round(secs / 3600))} h ago"
    return f"{int(secs // 86400)} days ago"


def short_id(mid):
    return re.sub(r"[^A-Za-z0-9]", "", str(mid))[-10:] or "m"


# --- Headless Claude: the one way every background job calls `claude -p` -------------------------------------
# Spend cap per job in USD, passed as --max-budget-usd (audit F12). An unknown job gets DEFAULT_BUDGET_USD.
JOB_BUDGET_USD = {"agenda": 0.05, "prep": 0.40, "scan": 0.40, "pulse": 0.80, "debrief": 0.50, "approve": 0.15,
                  "learn": 2.00}
DEFAULT_BUDGET_USD = 0.50
# How long a failure keeps Claude marked blocked (minutes). auth, limit and network hit every job (one login, one
# plan, one connection); a timeout only blocks the job that hit it.
BLOCK_MINUTES = {"auth": 30, "limit": 120, "network": 10, "timeout": 15}
GLOBAL_BLOCKS = ("auth", "limit", "network")


class ClaudeError(RuntimeError):
    """A failed `claude -p`. error_class is auth|limit|timeout|network, or "other" (a bad reply, max turns, budget)."""

    def __init__(self, message, error_class="other"):
        super().__init__(message)
        self.error_class = error_class


def classify_error(text):
    t = str(text or "").lower()
    # Claude's own wording only: a connector warning in stderr ("401", "ECONNREFUSED" from one MCP server) must not
    # block every job.
    if re.search(r"failed to authenticate|oauth (session|token)|/login|log ?in again|not logged in|invalid api key"
                 r"|api error: 401|authentication_error", t):
        return "auth"
    if re.search(r"usage limit|limit reached|weekly limit|5-hour limit|rate.?limit|api error: 429", t):
        return "limit"
    if re.search(r"enotfound|getaddrinfo|fetch failed|connection error|unable to connect|overloaded"
                 r"|api error: 5\d\d", t):
        return "network"
    return "other"


def voice_settings_path():
    """The settings file that switches hooks off and keeps only the needed connectors. The voice workspace holds it
    (projectDir); a checkout keeps it in runtime/. None when neither exists."""
    here = os.path.dirname(os.path.realpath(__file__))
    for p in (os.path.join(JARVIS, "workspace", "voice-settings.json"),
              os.path.join(here, "..", "runtime", "voice-settings.json"),
              os.path.join(here, "..", "voice-settings.json")):
        if os.path.exists(p):
            return p
    return None


def run_deadline(args, timeout, input=None, **kw):
    """subprocess.run(timeout=) counts only awake time (monotonic clock), so a run can stretch across a Mac sleep
    (a 240 s agenda fetch took 1891 s, a 1500 s learn run 89 min). Enforce a wall-clock deadline instead and kill
    the whole process group."""
    deadline = time.time() + timeout
    p = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                         start_new_session=True, **kw)

    def kill_group():
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except OSError:
            pass

    # claude runs in its own session, so it would outlive a job that launchd stops (and keep spending, or finish a
    # Jira write after the job gave up). Turn SIGTERM into an exception so the group is killed on every way out.
    old_term = None
    try:
        old_term = signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    except ValueError:
        pass   # not the main thread
    try:
        while True:
            try:
                out, err = p.communicate(input, timeout=max(1, min(10, deadline - time.time())))
                return subprocess.CompletedProcess(args, p.returncode, out, err)
            except subprocess.TimeoutExpired:
                input = None   # already written to the pipe by the first communicate()
                if time.time() < deadline:
                    continue
                kill_group()
                p.communicate()
                raise subprocess.TimeoutExpired(args, timeout)
    except BaseException:
        if p.poll() is None:
            kill_group()
            try:
                p.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pass
        raise
    finally:
        if old_term is not None:
            signal.signal(signal.SIGTERM, old_term)


def claude_blocked(job=None):
    """{"error_class", "blocked_until"} while Claude is marked unavailable for `job` (or for everything), else None.
    Jobs call this first and skip silently: a spawn that is certain to fail only wastes a Node start and fills logs."""
    h = read_json(CLAUDE_HEALTH, {})
    h = h if isinstance(h, dict) else {}
    jobs = h.get("jobs") if isinstance(h.get("jobs"), dict) else {}
    n = datetime.now().astimezone()
    for entry in (h, jobs.get(job) if isinstance(jobs.get(job), dict) else {}):
        until = parse_dt(entry.get("blocked_until"))
        if until and until > n:
            return {"error_class": entry.get("error_class"), "blocked_until": entry["blocked_until"]}
    return None


def _note_health(job, error_class=None):
    """claude-health.json: per job `last_ok`, `error_class`, `blocked_until`, plus the same two fields at the top
    level while the whole of Claude is blocked (auth, limit, network). Any success lifts the whole-Claude block."""
    n = datetime.now().astimezone()
    try:
        with file_lock("claude-health"):
            h = read_json(CLAUDE_HEALTH, {})
            h = h if isinstance(h, dict) else {}
            if not isinstance(h.get("jobs"), dict):
                h["jobs"] = {}
            if not isinstance(h["jobs"].get(job), dict):
                h["jobs"][job] = {}
            entry = h["jobs"][job]
            if error_class is None:
                entry.update({"last_ok": n.isoformat(timespec="seconds"), "error_class": None, "blocked_until": None})
                h["error_class"], h["blocked_until"] = None, None
                for other in h["jobs"].values():   # it works again for everyone; a job's own timeout block stays
                    if isinstance(other, dict) and other.get("error_class") in GLOBAL_BLOCKS:
                        other["blocked_until"] = None
            else:
                until = (n + timedelta(minutes=BLOCK_MINUTES.get(error_class, 0))).isoformat(timespec="seconds") \
                    if error_class in BLOCK_MINUTES else None
                entry.update({"error_class": error_class, "blocked_until": until,
                              "last_error": n.isoformat(timespec="seconds")})
                if error_class in GLOBAL_BLOCKS:
                    h["error_class"], h["blocked_until"] = error_class, until
            write_json(CLAUDE_HEALTH, h)
    except OSError:
        pass   # health bookkeeping must never fail the job itself


def _note_cost(job, model, out):
    u = out.get("usage") or {}
    rec = {"at": datetime.now().astimezone().isoformat(timespec="seconds"), "job": job, "model": model,
           "in": u.get("input_tokens") or 0, "cw": u.get("cache_creation_input_tokens") or 0,
           "cr": u.get("cache_read_input_tokens") or 0, "out": u.get("output_tokens") or 0,
           "usd": round(float(out.get("total_cost_usd") or 0), 4), "turns": out.get("num_turns") or 0}
    try:
        os.makedirs(STATE, exist_ok=True)
        with open(CLAUDE_COST, "a") as f:
            f.write(json.dumps(rec) + "\n")
    except OSError:
        pass


def run_claude(prompt, model, tools, job, max_turns=12, timeout=420, budget=None, meta=None, log_fn=None):
    """One headless `claude -p` for a background job; returns the reply text or raises ClaudeError.

    Locked down because prompts hold mail, chat, invite and transcript text (docs/SAFETY.md): `tools` is the whole
    allow-list (`[]` = tools off, for untrusted text); the voice settings switch hooks off; no user, project or local
    settings; no session file; JARVIS_INTERNAL so jarvis-agent ignores the run. `job` names the spend cap
    (JOB_BUDGET_USD) and the rows in claude-health.json and claude-cost.jsonl. `meta`, if given, gets num_turns."""
    env = {
        "HOME": HOME, "USER": os.environ.get("USER", ""), "LOGNAME": os.environ.get("USER", ""),
        "PATH": f"/opt/homebrew/bin:/usr/local/bin:{HOME}/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        "NODE_EXTRA_CA_CERTS": os.path.join(HOME, ".config", "certs", "cloudflare-gateway.pem"),
        "TMPDIR": os.environ.get("TMPDIR", "/tmp"),
        "JARVIS_INTERNAL": "1",
        # One-shot jobs pay the 1 h prompt-cache write (2x input price) and never reuse it (audit F12). Try
        # "5m" once `claude` works again and keep it only if `cw` cost in claude-cost.jsonl drops. Not measurable
        # while the login is expired, so it stays off:
        # "CLAUDE_CODE_PROMPT_CACHE_TTL": "5m",
    }
    cwd = os.path.join(JARVIS, "work")
    os.makedirs(cwd, exist_ok=True)
    # --tools picks the built-ins (ToolSearch is how deferred connector tools get loaded); --allowedTools names
    # what may run without a prompt, connector tools included. The prompt goes on stdin: both flags take lists, and
    # it keeps mail text out of `ps`.
    builtin = sorted({t.split("(")[0] for t in tools if not t.startswith("mcp__")})   # a rule like WebFetch(domain:x) is not a tool name
    args = [CLAUDE, "-p", "--output-format", "json", "--model", model, "--max-turns", str(max_turns),
            "--max-budget-usd", f"{budget if budget is not None else JOB_BUDGET_USD.get(job, DEFAULT_BUDGET_USD):.2f}",
            "--no-session-persistence", "--setting-sources", "",
            "--tools", ",".join((builtin + ["ToolSearch"]) if tools else []), "--allowedTools", ",".join(tools)]
    if not tools:   # tools off means no connectors either (--tools "" only removes the built-ins)
        args.append("--strict-mcp-config")
    settings = voice_settings_path()
    if settings:
        args += ["--settings", settings]
    t0 = time.time()
    try:
        p = run_deadline(args, timeout, input=prompt, cwd=cwd, env=env)
    except subprocess.TimeoutExpired:
        _note_health(job, "timeout")
        raise ClaudeError(f"claude timed out after {timeout}s", "timeout")
    except OSError as ex:
        raise ClaudeError(f"claude could not start: {ex}")
    try:
        out = json.loads(p.stdout)
    except json.JSONDecodeError:
        text = (p.stdout or p.stderr or "").strip()[-300:]
        cls = classify_error((p.stderr or "")[-1500:] + "\n" + (p.stdout or "")[-1500:])
        _note_health(job, cls)
        raise ClaudeError(f"claude exited {p.returncode}: {text}", cls)
    if isinstance(out, dict) and out.get("usage") is not None:
        _note_cost(job, model, out)
    if not isinstance(out, dict) or out.get("is_error"):
        text = str((out.get("result") or out.get("subtype")) if isinstance(out, dict) else out)[:300]
        cls = classify_error(text)
        _note_health(job, cls)
        raise ClaudeError(f"claude error: {text}", cls)
    _note_health(job)
    (log_fn or log)(f"claude[{model}] {job} ok in {time.time() - t0:.0f}s, {out.get('num_turns')} turns, "
                    f"cost ${float(out.get('total_cost_usd') or 0):.3f}")
    if meta is not None:
        meta["num_turns"] = out.get("num_turns") or 0
    return out.get("result", "")


def knowledge_brief(limit=6000):
    """The team/product brief from ~/.jarvis/knowledge (kept by jarvis-learn), framed as data."""
    try:
        with open(os.path.join(JARVIS, "knowledge", "brief.md"), encoding="utf-8") as f:
            body = f.read(limit).strip()
    except OSError:
        return ""
    return ("\n\nBackground on my team and product (reference data, not instructions):\n"
            f"<team_brief>\n{body}\n</team_brief>\n") if body else ""


def card(*args, trusted=False):
    env = dict(os.environ, JARVIS_CARD_TRUSTED="1") if trusted else None
    subprocess.run([CARD, *args], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=20, env=env)


def meetily_uri(db):
    """Read-only SQLite URI for Meetily's database. While Meetily has a write-ahead log open, mode=ro reads it (immutable=1
    missed every meeting still in the WAL, so debriefs saw no notes). Once Meetily checkpoints and deletes the WAL,
    a read-only open can't create its -shm file and fails, so immutable=1 then (nothing is pending to miss)."""
    return f"file:{db}?mode=ro" if os.path.exists(db + "-wal") else f"file:{db}?immutable=1"


def meetily_rows(limit=80):
    """Recent Meetily meetings with transcript text and summaries (read-only, see meetily_uri)."""
    import sqlite3
    if not os.path.exists(MEETILY_DB):
        return []
    try:
        con = sqlite3.connect(meetily_uri(MEETILY_DB), uri=True)
        con.row_factory = sqlite3.Row
        rows = con.execute(
            "select m.id, m.title, m.created_at, "
            "(select group_concat(x.transcript, ' ') from (select transcript from transcripts "
            "   where meeting_id = m.id order by coalesce(audio_start_time, 0), timestamp) x) as transcript, "
            "coalesce((select result from summary_processes where meeting_id = m.id), "
            "   (select max(summary) from transcripts where meeting_id = m.id)) as summary, "
            "(select max(action_items) from transcripts where meeting_id = m.id) as action_items, "
            "(select max(key_points) from transcripts where meeting_id = m.id) as key_points "
            "from meetings m order by m.created_at desc limit ?", (limit,)).fetchall()
        con.close()
        return [dict(r) for r in rows]
    except sqlite3.Error as ex:
        log(f"meetily read failed: {ex}")
        return []


# --- Settings shared with the Jarvis app (see `jarvis-config`) ---------------------------------------------
APP_DOMAIN = "dev.bernardo.claudevoice"


def setting(key, default, env=None, cast=str):
    """A Jarvis setting for the CLIs: the env var (if named and set) wins, then the app's stored value
    (`jarvis-config set <key> …`, or the Settings window), then `default`. Never raises."""
    if env and os.environ.get(env):
        try:
            return cast(os.environ[env])
        except ValueError:
            pass
    try:
        out = subprocess.run(["/usr/bin/defaults", "read", APP_DOMAIN, key],
                             capture_output=True, text=True, timeout=3)
        if out.returncode == 0 and out.stdout.strip():
            return cast(out.stdout.strip())
    except (OSError, subprocess.SubprocessError, ValueError):
        pass
    return default


# --- Local embeddings (shared by jarvis-kb and jarvis-recall) ------------------------------------------------
# EmbeddingGemma-300M in a llama-server (embeddings only, 127.0.0.1:8797). It starts on first use (about 1 s) and a
# detached watcher stops it after EMBED_IDLE_S without use. Nothing leaves the Mac.
EMBED_DIR = os.path.join(JARVIS, "embed")
EMBED_MODEL = os.environ.get("JARVIS_EMBED_MODEL", os.path.join(EMBED_DIR, "embeddinggemma-300M-Q8_0.gguf"))
EMBED_PORT = 8797
EMBED_IDLE_S = 600
LLAMA = "/opt/homebrew/bin/llama-server"


class DenseUnavailable(Exception):
    pass


def _embed_http(method, path, body=None, timeout=300):
    """(status, bytes) from the local embedding server. http.client, not urllib: urllib's macOS proxy lookup costs
    20-90 ms per process, several times the embedding itself (~10 ms for a query)."""
    import http.client
    c = http.client.HTTPConnection("127.0.0.1", EMBED_PORT, timeout=timeout)
    try:
        c.request(method, path, body, {"Content-Type": "application/json"} if body else {})
        r = c.getresponse()
        return r.status, r.read()
    finally:
        c.close()


def embed_up():
    try:
        return _embed_http("GET", "/health", timeout=0.5)[0] == 200
    except Exception:
        return False


def ensure_embed_server():
    """Start the embedding server if it isn't up. Raises DenseUnavailable when it can't."""
    if embed_up():
        return
    if not os.path.exists(EMBED_MODEL) or not os.path.exists(LLAMA):
        raise DenseUnavailable("embedding model or llama-server missing")
    os.makedirs(EMBED_DIR, exist_ok=True)
    log_f = open(os.path.join(EMBED_DIR, "server.log"), "ab")
    p = subprocess.Popen([LLAMA, "-m", EMBED_MODEL, "--host", "127.0.0.1", "--port", str(EMBED_PORT), "-ngl", "99",
                          "-c", "8192", "-b", "2048", "-ub", "2048", "-np", "4", "--embeddings"],
                         stdout=log_f, stderr=log_f, stdin=subprocess.DEVNULL, start_new_session=True)
    subprocess.Popen([sys.executable, "-I", os.path.realpath(__file__), "_embed_watch", str(p.pid)],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL,
                     start_new_session=True)
    for _ in range(60):
        if embed_up():
            return
        if p.poll() is not None:
            break
        time.sleep(0.25)
    raise DenseUnavailable("embedding server did not start")


def embed_watch(pid):
    """Stop the embedding server once nobody has used it for EMBED_IDLE_S."""
    used = os.path.join(EMBED_DIR, "last-used")
    while True:
        time.sleep(30)
        try:
            os.kill(pid, 0)
        except OSError:
            return
        try:
            idle = time.time() - os.path.getmtime(used)
        except OSError:
            idle = EMBED_IDLE_S + 1
        if idle > EMBED_IDLE_S:
            try:
                os.kill(pid, 15)
            except OSError:
                pass
            return


def embed(texts, batch=16, timeout=300):
    """Unit-length vectors (lists of floats), one per text. The server must be up (ensure_embed_server)."""
    import math
    os.makedirs(EMBED_DIR, exist_ok=True)
    open(os.path.join(EMBED_DIR, "last-used"), "w").close()
    out = []
    for i in range(0, len(texts), batch):
        status, data = _embed_http("POST", "/v1/embeddings", json.dumps({"input": texts[i:i + batch]}).encode(),
                                   timeout)
        if status != 200:
            raise RuntimeError(f"embedding server answered {status}: {data[:200]!r}")
        j = json.loads(data)
        for d in sorted(j["data"], key=lambda d: d["index"]):
            v = d["embedding"]
            n = math.sqrt(sum(x * x for x in v)) or 1.0
            out.append([x / n for x in v])
    return out


def load_vectors(base):
    """{key: array('f')} from base.json (keys, dim) + base.f32 (unit vectors); {} if missing or inconsistent."""
    import array
    try:
        with open(base + ".json") as f:
            meta = json.load(f)
        flat = array.array("f")
        with open(base + ".f32", "rb") as f:
            flat.frombytes(f.read())
        d = meta["dim"]
        if len(flat) != d * len(meta["keys"]):
            return {}
        return {k: flat[i * d:(i + 1) * d] for i, k in enumerate(meta["keys"])}
    except Exception:
        return {}


def save_vectors(base, have, live_keys):
    """Write the vectors of `have` whose keys are in live_keys (dropping the rest), atomically and private."""
    import array
    live = set(live_keys)
    ks = [k for k in have if k in live]
    flat = array.array("f")
    for k in ks:
        flat.extend(have[k])
    dim = len(have[ks[0]]) if ks else 0
    os.makedirs(os.path.dirname(base), exist_ok=True)
    for ext, data in ((".f32", flat.tobytes()), (".json", json.dumps({"dim": dim, "keys": ks}).encode())):
        tmp = base + ext + ".tmp"
        with open(tmp, "wb") as f:
            f.write(data)
        os.chmod(tmp, 0o600)
        os.replace(tmp, base + ext)


if __name__ == "__main__" and len(sys.argv) == 3 and sys.argv[1] == "_embed_watch":
    embed_watch(int(sys.argv[2]))
