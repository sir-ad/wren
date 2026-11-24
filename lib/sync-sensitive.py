#!/usr/bin/env python3 -I
"""Copy lib/sensitive.txt into the generated block of Memory.swift.

    python3 lib/sync-sensitive.py          rewrite the block
    python3 lib/sync-sensitive.py --check  exit 1 when the block is stale (for a pre-commit run)
"""
import os, sys

HERE = os.path.dirname(os.path.realpath(__file__))
SRC = os.path.join(HERE, "sensitive.txt")
SWIFT = os.path.join(HERE, "..", "claude-voice", "macapp", "Sources", "ClaudeVoice", "Memory.swift")
BEGIN = "    // BEGIN GENERATED sensitive.txt (python3 lib/sync-sensitive.py; do not edit by hand)\n"
END = "    // END GENERATED sensitive.txt\n"


def terms():
    out = []
    with open(SRC, encoding="utf-8") as f:
        for line in f:
            t = line.strip().lower()
            if t and not t.startswith("#"):
                out.append(t)
    return out


def block():
    body = "".join('        "%s",\n' % t.replace("\\", "\\\\").replace('"', '\\"') for t in terms())
    return BEGIN + "    static let sensitiveTerms: [String] = [\n" + body + "    ]\n" + END


def main():
    with open(SWIFT, encoding="utf-8") as f:
        text = f.read()
    a, b = text.find(BEGIN), text.find(END)
    if a < 0 or b < a:
        print("markers not found in Memory.swift", file=sys.stderr)
        return 2
    new = text[:a] + block() + text[b + len(END):]
    if "--check" in sys.argv:
        if new != text:
            print("Memory.swift sensitive block is stale: run python3 lib/sync-sensitive.py", file=sys.stderr)
            return 1
        return 0
    if new != text:
        with open(SWIFT, "w", encoding="utf-8") as f:
            f.write(new)
    return 0


if __name__ == "__main__":
    sys.exit(main())
