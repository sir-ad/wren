#!/usr/bin/env python3
"""Time `jarvis-agent hook` end to end (interpreter start included) on a temporary HOME.

    python3 tests/s1_hook_bench.py [N=200]

Sends N synthetic Claude Code events (prompt, tool calls, stop) across 6 sessions, prints p50/p95/max in ms and
fails (exit 1) when wall p95 >= 60 ms (a busy machine inflates it; the CPU line is the stable one) or an event's state didn't land in agents.json.
"""
import json, os, resource, statistics, subprocess, sys, tempfile, time

AGENT = os.path.join(os.path.dirname(os.path.realpath(__file__)), "..", "bin", "jarvis-agent")


def main(n):
    home = tempfile.mkdtemp(prefix="jarvis-bench-")
    env = {"HOME": home, "PATH": "/usr/bin:/bin"}
    os.makedirs(os.path.join(home, ".claude", "projects"), exist_ok=True)
    transcript = os.path.join(home, ".claude", "projects", "t.jsonl")
    with open(transcript, "w") as f:                       # a head with one huge line, like real transcripts
        f.write(json.dumps({"type": "summary", "pad": "x" * 60000}) + "\n")
        f.write(json.dumps({"type": "user", "message": {"role": "user", "content": "fix the login redirect loop"}}) + "\n")
    cycle = [("UserPromptSubmit", {"prompt": "refactor the billing module please"}),
             ("PreToolUse", {"tool_name": "Bash", "tool_input": {"command": "npm test"}}),
             ("PostToolUse", {"tool_name": "Bash", "tool_input": {"command": "TOKEN=abc123 npm run build"}}),
             ("PostToolUse", {"tool_name": "Edit", "tool_input": {"file_path": "/x/y/Foo.swift"}}),
             ("Notification", {"message": "Claude needs your permission"}),
             ("Stop", {})]
    times, cpus, bad = [], [], 0
    for i in range(n):
        sid = "bench-%d" % (i % 6)
        event, extra = cycle[(i // 6) % len(cycle)]
        payload = {"hook_event_name": event, "session_id": sid, "cwd": "/Users/x/proj%d" % (i % 6),
                   "transcript_path": transcript, **extra}
        if event == "UserPromptSubmit" and i % 12 == 0:
            payload.pop("prompt")                          # exercise the transcript fallback too
        r0 = resource.getrusage(resource.RUSAGE_CHILDREN)
        t = time.perf_counter()
        subprocess.run([AGENT, "hook"], input=json.dumps(payload).encode(), env=env, capture_output=True)
        times.append((time.perf_counter() - t) * 1000)
        r1 = resource.getrusage(resource.RUSAGE_CHILDREN)
        cpus.append((r1.ru_utime + r1.ru_stime - r0.ru_utime - r0.ru_stime) * 1000)
        with open(os.path.join(home, ".jarvis", "state", "agents.json")) as f:
            rows = {e["session_id"]: e for e in json.load(f)}
        if sid not in rows or rows[sid].get("ts", 0) < int(time.time()) - 5:
            bad += 1
    times.sort()
    cpus.sort()
    p50, p95 = statistics.median(times), times[int(len(times) * 0.95) - 1]
    print("hook x%d: p50 %.1f ms, p95 %.1f ms, max %.1f ms; lost state writes: %d" % (n, p50, p95, times[-1], bad))
    print("   cpu time per hook (load-independent): p50 %.1f ms, p95 %.1f ms" % (
        statistics.median(cpus), cpus[int(len(cpus) * 0.95) - 1]))
    return 0 if p95 < 60 and bad == 0 else 1


if __name__ == "__main__":
    sys.exit(main(int(sys.argv[1]) if len(sys.argv) > 1 else 200))
