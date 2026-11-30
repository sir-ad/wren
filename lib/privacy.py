"""Off the record: one reader for ~/.jarvis/state/private-until, so every writer honours it the same way.

The app writes the file when the user says "off the record" (epoch seconds, until when) and removes it on "back on".
Swift reads it through `Privacy.isOff` (Privacy.swift); Python scripts read it here, and both agree: a number in the
future means private; no file means not private; a file that is there but can't be read as a number (a torn write)
also means private, because it only exists while the user asked for privacy ("back on the record" deletes it).

    import privacy
    if privacy.is_private(HOME): return          # before reading mail or chat, or writing a log or memory

Pass the script's own HOME so tests with a temporary HOME see their own file. docs/SAFETY.md: every new writer checks it.
Python 3.9, stdlib only.
"""
import os
import time


def private_path(home=None):
    return os.path.join(home or os.path.expanduser("~"), ".jarvis", "state", "private-until")


def private_until(home=None, now=None):
    """Epoch seconds until which we are off the record, or None when we are not."""
    try:
        with open(private_path(home), encoding="utf-8") as f:
            raw = f.read().strip()
    except FileNotFoundError:
        return None
    except (OSError, ValueError):
        return float("inf")                         # exists but unreadable: stay private
    try:
        until = float(raw)
    except ValueError:
        return float("inf")
    return until if until > (time.time() if now is None else now) else None


def is_private(home=None, now=None):
    return private_until(home, now) is not None
