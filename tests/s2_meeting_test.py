#!/usr/bin/env python3
"""S2 meeting/knowledge tests: the `jarvis-kb search --json` shape that MeetingIntel.kbContext parses (F03).
A temporary HOME holds a tiny knowledge base, so the real index is never read or rebuilt. No network, no Jev,
no embedding server (the temp HOME has no model, so search falls back to BM25).

    python3 tests/s2_meeting_test.py

The Swift side (parse, cosine floor, de-duplication) is `MeetingIntel.kbParseSelfTest()`, run by
`ClaudeVoice --meeting-check`.
"""
import importlib.machinery, importlib.util, json, os, subprocess, sys, tempfile, unittest

ROOT = os.path.join(os.path.dirname(os.path.realpath(__file__)), "..")
KB = os.path.join(ROOT, "bin", "jarvis-kb")
KEYS = {"file", "title", "heading", "snippet", "cos", "jev"}
TOP = {"results", "answerable", "best", "source", "reranked"}

DOC = """---
title: Attendance Regularization
---
# Attendance Regularization

## Cancellation

If an employee changes their mind after the attendance regularization request was approved, they can cancel it.

## Approval

Managers approve attendance regularization requests in the Regularization workflow.
"""


def load_kb(home):
    old = os.environ.get("HOME")
    os.environ["HOME"] = home
    try:
        loader = importlib.machinery.SourceFileLoader("jarvis_kb", KB)
        spec = importlib.util.spec_from_loader("jarvis_kb", loader)
        mod = importlib.util.module_from_spec(spec)
        loader.exec_module(mod)
        return mod
    finally:
        if old is None:
            os.environ.pop("HOME", None)
        else:
            os.environ["HOME"] = old


class FormatJsonCase(unittest.TestCase):
    """format_json() directly: the golden shape for each kind of search result."""

    @classmethod
    def setUpClass(cls):
        cls.kb = load_kb(tempfile.mkdtemp(prefix="jarvis-s2-"))

    def res(self, score, **extra):
        r = {"file": "docs/a.md", "title": "T", "heading": "H", "score": score, "snippet": "snip", "cand_rank": 1}
        r.update(extra)
        return r

    def test_dense_no_rerank(self):
        out = self.kb.format_json([self.res(0.797)], {"reranked": False, "answer": None, "source": "dense", "top_cos": 0.797})
        self.assertEqual(out, {
            "results": [{"file": "docs/a.md", "title": "T", "heading": "H", "snippet": "snip", "cos": 0.797, "jev": None}],
            "answerable": True, "best": 0.797, "source": "dense", "reranked": False})

    def test_dense_below_answer_floor(self):
        out = self.kb.format_json([self.res(0.58)], {"reranked": False, "answer": None, "source": "dense", "top_cos": 0.58})
        self.assertFalse(out["answerable"])
        self.assertEqual(out["best"], 0.58)

    def test_reranked(self):
        out = self.kb.format_json([self.res(0.71, jev=0.93)], {"reranked": True, "answer": 0.88, "source": "dense", "top_cos": 0.71})
        self.assertEqual(out["results"][0]["jev"], 0.93)
        self.assertEqual(out["results"][0]["cos"], 0.71)
        self.assertTrue(out["answerable"])
        self.assertTrue(out["reranked"])

    def test_reranked_says_no(self):
        out = self.kb.format_json([self.res(0.7, jev=0.2)], {"reranked": True, "answer": 0.1, "source": "dense", "top_cos": 0.7})
        self.assertFalse(out["answerable"])

    def test_bm25_has_no_cosine(self):
        out = self.kb.format_json([self.res(14.2)], {"reranked": False, "answer": None, "source": "bm25", "top_cos": None})
        self.assertIsNone(out["results"][0]["cos"])   # a BM25 score is not a cosine: the app's 0.62 floor must not see it
        self.assertIsNone(out["answerable"])
        self.assertIsNone(out["best"])
        self.assertEqual(out["source"], "bm25")

    def test_empty(self):
        out = self.kb.format_json([], {"reranked": False, "answer": None, "source": "bm25", "top_cos": None})
        self.assertEqual(out["results"], [])
        json.dumps(out)


class CliCase(unittest.TestCase):
    """The real script against a tiny index in a temp HOME."""

    @classmethod
    def setUpClass(cls):
        cls.home = tempfile.mkdtemp(prefix="jarvis-s2-")
        docs = os.path.join(cls.home, ".jarvis", "help-kb", "docusauras", "docs")
        os.makedirs(docs)
        with open(os.path.join(docs, "regularization.md"), "w") as f:
            f.write(DOC)

    def run_kb(self, *args):
        env = {"HOME": self.home, "PATH": "/usr/bin:/bin"}
        return subprocess.run(["/usr/bin/python3", KB] + list(args), capture_output=True, text=True, env=env, timeout=60)

    def test_json_shape_bm25(self):
        r = self.run_kb("search", "can approved attendance regularization be cancelled", "-n", "1", "--json", "--no-rerank", "--bm25")
        self.assertEqual(r.returncode, 0, r.stderr)
        out = json.loads(r.stdout)           # the whole stdout is one JSON object: no prose header
        self.assertEqual(set(out), TOP)
        self.assertEqual(out["source"], "bm25")
        self.assertFalse(out["reranked"])
        self.assertEqual(len(out["results"]), 1)
        hit = out["results"][0]
        self.assertEqual(set(hit), KEYS)
        self.assertTrue(hit["file"].endswith("regularization.md"))
        self.assertEqual(hit["heading"], "Cancellation")
        self.assertIsNone(hit["cos"])
        self.assertIsNone(hit["jev"])

    def test_json_without_bm25_flag_falls_back_without_a_model(self):
        r = self.run_kb("search", "attendance regularization cancel", "-n", "2", "--json", "--no-rerank")
        self.assertEqual(r.returncode, 0, r.stderr)
        out = json.loads(r.stdout)
        self.assertEqual(set(out), TOP)
        self.assertLessEqual(len(out["results"]), 2)

    def test_no_match_is_an_empty_list(self):
        r = self.run_kb("search", "zzzzqqq", "--json", "--no-rerank", "--bm25")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(json.loads(r.stdout)["results"], [])

    def test_missing_kb_still_prints_json(self):
        empty = tempfile.mkdtemp(prefix="jarvis-s2-")
        r = subprocess.run(["/usr/bin/python3", KB, "search", "x", "--json", "--no-rerank"], capture_output=True, text=True,
                           env={"HOME": empty, "PATH": "/usr/bin:/bin"}, timeout=60)
        self.assertEqual(r.returncode, 1)
        out = json.loads(r.stdout)
        self.assertEqual(out["results"], [])
        self.assertIn("error", out)

    def test_plain_search_is_unchanged(self):
        r = self.run_kb("search", "attendance regularization cancel", "-n", "1", "--no-rerank", "--bm25")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("regularization.md", r.stdout)
        self.assertFalse(r.stdout.lstrip().startswith("{"))


if __name__ == "__main__":
    unittest.main()
