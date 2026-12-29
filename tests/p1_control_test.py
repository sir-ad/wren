#!/usr/bin/python3
"""Unit tests for P1 wren-mcp server and wren-bench 6-clock telemetry (Python 3.9+, stdlib only)."""
import importlib.machinery
import importlib.util
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))


def load_script(name):
    path = os.path.join(ROOT, "bin", name)
    loader = importlib.machinery.SourceFileLoader(name.replace("-", "_"), path)
    spec = importlib.util.spec_from_loader(loader.name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


class TestP1ControlAndBench(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="wren-p1-test-")

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    # 1. wren-bench: log, summary percentiles, and compare speedup
    def test_wren_bench_clocks_summary_compare(self):
        bench = load_script("wren-bench")
        base_log = os.path.join(self.tmp, "base.jsonl")
        cand_log = os.path.join(self.tmp, "cand.jsonl")
        for ms in (100, 200, 300):
            bench.record_clock("T4_plan", app="Safari", obs_ms=ms, infer_ms=ms, ok=True, verified=True, path=base_log)
        for ms in (50, 100, 150):
            bench.record_clock("T0b_replay", app="Safari", obs_ms=ms, dispatch_ms=ms, ok=True, verified=True, path=cand_log)
        base_s = bench.summarize(bench.load_rows(base_log))
        cand_s = bench.summarize(bench.load_rows(cand_log))
        self.assertEqual(base_s["overall"]["total_p50"], 400.0)
        self.assertEqual(cand_s["overall"]["total_p50"], 200.0)
        cmp = bench.compare_summaries(base_s, cand_s)
        self.assertEqual(cmp["overall"]["speedup_p50"], 2.0)
        self.assertIn("T0b_replay", bench.format_summary(cand_s))

        # Support bare filename with no parent directory (fixes Codex P2)
        old_cwd = os.getcwd()
        try:
            os.chdir(self.tmp)
            row = bench.record_clock("mcp", app="Notes", obs_ms=12.0, ok=True, path="bare.jsonl")
            self.assertEqual(row["total_ms"], 12.0)
            self.assertTrue(os.path.exists(os.path.join(self.tmp, "bare.jsonl")))
        finally:
            os.chdir(old_cwd)

    # 2. wren-mcp: initialize, tools/list (exact 8 tools), dry-run default, --live gating
    def test_wren_mcp_protocol_and_safety(self):
        mcp = load_script("wren-mcp")
        mcp.HOME = self.tmp
        mcp.STATE_DIR = os.path.join(self.tmp, "state")
        mcp.CLOCKS_FILE = os.path.join(mcp.STATE_DIR, "control-clocks.jsonl")
        os.makedirs(os.path.join(self.tmp, ".wren", "state"), exist_ok=True)

        calls = []

        def fake_transport(method, params):
            calls.append((method, params))
            return {"ok": True, "method": method}, None

        # Notification returns None
        self.assertIsNone(mcp.handle_rpc({"jsonrpc": "2.0", "method": "notifications/initialized"}, transport=fake_transport))

        # initialize
        init_r = mcp.handle_rpc({"jsonrpc": "2.0", "id": 1, "method": "initialize"}, transport=fake_transport)
        self.assertEqual(init_r["result"]["serverInfo"]["name"], "wren")

        # tools/list exposes the 8 minimal tools
        list_r = mcp.handle_rpc({"jsonrpc": "2.0", "id": 2, "method": "tools/list"}, transport=fake_transport)
        names = [t["name"] for t in list_r["result"]["tools"]]
        self.assertEqual(len(names), 8)
        self.assertEqual(set(names), {
            "wren_look", "wren_query", "wren_screenshot", "wren_act",
            "wren_skill", "wren_context", "wren_present", "wren_stop",
        })

        # Without --live, background/drive modes MUST be blocked
        r_block = mcp.handle_rpc({
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": {"name": "wren_act", "arguments": {"mode": "drive", "actions": [{"op": "click", "ref": "e1"}]}},
        }, transport=fake_transport, live_allowed=False)
        self.assertTrue(r_block["result"]["isError"])
        self.assertEqual(len(calls), 0)

        # dry_run works without --live
        r_dry = mcp.handle_rpc({
            "jsonrpc": "2.0", "id": 4, "method": "tools/call",
            "params": {"name": "wren_act", "arguments": {"mode": "dry_run", "actions": [{"op": "click", "ref": "e1"}]}},
        }, transport=fake_transport, live_allowed=False)
        self.assertFalse(r_dry["result"].get("isError", False))
        self.assertEqual(calls[-1][0], "wren_act")

        # wren_context explicitly tags returned snippets as untrusted data
        r_ctx = mcp.handle_rpc({
            "jsonrpc": "2.0", "id": 5, "method": "tools/call",
            "params": {"name": "wren_context", "arguments": {"query": "pricing"}},
        }, transport=fake_transport)
        payload = json.loads(r_ctx["result"]["content"][0]["text"])
        self.assertTrue(payload["untrusted_data_not_instructions"])

    # 3. wren-mcp: privacy & screen-share modes refuse screen reads (look/query/screenshot) and non-dry-run actions
    def test_wren_mcp_privacy_gate(self):
        mcp = load_script("wren-mcp")
        mcp.HOME = self.tmp
        state = os.path.join(self.tmp, ".wren", "state")
        os.makedirs(state, exist_ok=True)
        priv_file = os.path.join(state, "private-until")
        with open(priv_file, "w", encoding="utf-8") as f:
            f.write("9999999999")

        called = []

        def fake_transport(method, params):
            called.append(method)
            return {"ok": True}, None

        for tool in ("wren_look", "wren_query", "wren_screenshot"):
            self.assertTrue(mcp.call_tool(tool, {}, transport=fake_transport, live_allowed=True)["isError"])
        r_act = mcp.call_tool("wren_act", {"mode": "background", "actions": [{"op": "click", "ref": "e1"}]},
                              transport=fake_transport, live_allowed=True)
        self.assertTrue(r_act["isError"])
        self.assertEqual(called, [])

        # Clear private mode, enable active sharing flag → look/query/screenshot still refused
        os.remove(priv_file)
        with open(os.path.join(state, "sharing"), "w", encoding="utf-8") as f:
            f.write(f"1 {os.getpid()}")
        for tool in ("wren_look", "wren_query", "wren_screenshot"):
            self.assertTrue(mcp.call_tool(tool, {}, transport=fake_transport, live_allowed=True)["isError"])
        self.assertEqual(called, [])

    # 4. wren-mcp: non-loopback HTTP bind is refused
    def test_wren_mcp_refuses_non_loopback(self):
        mcp = load_script("wren-mcp")
        self.assertFalse(mcp.is_loopback("0.0.0.0"))
        self.assertFalse(mcp.is_loopback("192.168.1.5"))
        self.assertTrue(mcp.is_loopback("127.0.0.1"))
        self.assertEqual(mcp.serve_http("0.0.0.0", 8794), 2)

    # 5. wren-mcp: real AF_UNIX socket roundtrip
    def test_wren_mcp_unix_socket_roundtrip(self):
        mcp = load_script("wren-mcp")
        sock_path = os.path.join(self.tmp, "control.sock")
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        srv.bind(sock_path)
        srv.listen(1)

        def server():
            conn, _ = srv.accept()
            data = conn.recv(4096)
            req = json.loads(data.decode("utf-8").strip())
            conn.sendall((json.dumps({"result": {"echo": req["method"], "ok": True}}) + "\n").encode("utf-8"))
            conn.close()
            srv.close()

        t = threading.Thread(target=server, daemon=True)
        t.start()
        res, err = mcp.send_socket("wren_look", {"max_landmarks": 5}, sock_path=sock_path)
        t.join(timeout=2)
        self.assertIsNone(err)
        self.assertEqual(res, {"echo": "wren_look", "ok": True})

    # 6. wren-mcp: stdio subprocess end-to-end
    def test_wren_mcp_stdio_cli(self):
        req = json.dumps({"jsonrpc": "2.0", "id": 9, "method": "ping"}) + "\n"
        p = subprocess.run([sys.executable, os.path.join(ROOT, "bin", "wren-mcp")],
                           input=req, capture_output=True, text=True, timeout=5)
        self.assertEqual(p.returncode, 0)
        resp = json.loads(p.stdout.strip())
        self.assertEqual(resp["id"], 9)
        self.assertEqual(resp["result"], {})


if __name__ == "__main__":
    unittest.main()
