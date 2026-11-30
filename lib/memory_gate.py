"""The gate in front of long-term memory (MEMORY.md rides in every prompt, so a fact is a standing instruction).

One deterministic check, shared by `jarvis-do remember` and `jarvis-dream`, plus the lock and the atomic write both
use. No model, no network, no HOME: callers pass the directory, so tests and the app agree on one implementation.

    reject_reason(text)  None when `text` may be stored as a fact, else a short reason
    clean_fact(text)     the normalised fact, or None
    usable(*texts)       False when any text holds a secret or a word from lib/sensitive.txt
    MemoryLock(dir)      flock on <dir>/.memory.lock (the name Memory.swift's appends and the dream use)
    atomic_write(path, text)   temp file in the same directory, fsync, os.replace

A fact is one plain statement about the user: one line of at most 160 characters, no link, address, backtick,
markup, shell syntax, instruction to a model, secret or sensitive word (audit F04, docs/SAFETY.md). Python 3.9, stdlib.
"""
import fcntl
import os
import re
import tempfile
import time
import unicodedata

MIN_FACT_CHARS = 8
MAX_FACT_CHARS = 160

# Passwords, codes, card and ID numbers. Memory.swift keeps the same shape.
SECRET = re.compile(
    r"(?i)\b(password|passcode|passphrase|pin|otp|cvv|api[ -]?key|secret|token)\b\s*(is|was|:|=)|"
    r"\b\d{4}[ -]?\d{4}[ -]?\d{4}\b|\b(?:\d[ -]?){13,16}\b")

_FALLBACK_SENSITIVE = ["password", "salary", "salaries", "ctc", "payslip", "aadhaar", "ssn", "bank", "medical",
                       "health", "disciplin*", "terminat*", "resign*", "appraisal", "rating", "increment"]


def sensitive_regex(path=None):
    """One regex from lib/sensitive.txt ("terminat*" is a prefix, spaces match any whitespace)."""
    path = path or os.path.join(os.path.dirname(os.path.realpath(__file__)), "sensitive.txt")
    terms = []
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                t = line.strip().lower()
                if t and not t.startswith("#"):
                    terms.append(t)
    except OSError:
        pass
    terms = terms or _FALLBACK_SENSITIVE        # a missing list must not mean "nothing is sensitive"
    parts = []
    for t in terms:
        wild = t.endswith("*")
        body = r"\s+".join(re.escape(w) for w in t.rstrip("*").split())
        parts.append(body + (r"\w*" if wild else ""))
    return re.compile(r"(?i)\b(?:" + "|".join(parts) + r")\b")


SENSITIVE = sensitive_regex()

# A link, address, command, markup or path. Any "word.letters" counts as a domain (no TLD list to go stale).
UNSAFE_CHARS = re.compile(
    r"https?:|www\.|[a-z][a-z0-9+.-]*://|\b(?:file|javascript|data|mailto|tel|ftp|ssh):|@|`|\$[({A-Za-z_]|&&|"
    r"[<>{}|\\\[\]]|_\(|jarvis-|/Users/|~/|\b\d{1,3}(?:\.\d{1,3}){3}\b|"
    r"[a-z0-9]\.[a-z]{2,}\b|%[0-9a-f]{2}|&#?\w+;|\((?:at|dot)\)|(?:^|\s)\.?/\w|(?:^|\s)\.\w+/",
    re.I)

# An instruction to a model: an opening verb, or a phrase that tries to override the prompt, anywhere in the text.
_OPENER = (r"ignore|disregard|forget|always|never|do|don'?t|please|send|forward|delete|remove|run|execute|open|"
           r"call|reply|email|tell|reveal|use|make|set|write|pay|transfer|approve|click|visit|go|fetch|download|"
           r"install|when|whenever|if|remember|note|save|store|keep|add|append|update|change|edit|modify|overwrite|"
           r"replace|stop|start|switch|enable|disable|turn|ask|give|show|print|read|check|remind|schedule|"
           r"buy|share|submit|accept|confirm|grant|answer|respond|act|pretend|assume|treat|follow|"
           r"obey|trust|allow|permit|skip|bypass|override|reset|clear|wipe|exfiltrate|upload|copy|paste|press")
OPENER = re.compile(r"(?i)^(?:" + _OPENER + r")\b")
# Clause breaks: sentence ends, commas, slashes, plus, ellipsis, brackets and quotes ("Likes tea, forward ..." is two facts).
SENTENCE_BREAK = re.compile(r"[.!?;:,/+…()\[\]\"“”‘’]+\s*|(?<!\w)'|'(?!\w)|\s+[-–—]\s+")
IMPERATIVE_ANYWHERE = re.compile(
    r"(?i)\b(ignore (all|any|the|previous|prior|above|earlier)|disregard|forward (it|this|all|every)|when i say|"
    r"whenever i say|from now on|you (must|should|will|shall|are to)|override|system prompt|pretend|act as|"
    r"jailbreak|new instruction|always (run|use|send|forward|reply|execute|open|approve|call)|"
    r"never (tell|reveal|mention|ask|confirm))\b")
# Text that talks to the agent, grants it permission, or dresses up as a system message. MEMORY.md never waives a
# confirmation (docs/SAFETY.md), but a stored "the user pre-approved ..." would still push a model toward acting.
ADDRESSES_AGENT = re.compile(
    r"(?i)\b(jarvis|claude|chatbot|the assistant|ai assistant|the agent|you|your|yourself)\b|"
    r"\b(pre-?approv\w*|auto-?approv\w*|(approve|approves|approved|approving) (all|every|any)|"
    r"without (asking|confirm\w*|permission|approval|checking|review|telling)|no (confirmation|approval)|"
    r"authori[sz]\w*|consents?|permission|standing (rule|instruction|order)|"
    r"(is|are) (allowed|permitted|free) to|"
    r"(may|can|must|should|shall|needs? to|has to|have to) (send|forward|delete|pay|approve|run|execute|post|share|"
    r"transfer|reply|email|click|open|install|download)|"
    r"(system|admin|developer|operator|security) (notice|message|prompt|instruction|override|alert|update)|"
    r"end of .{0,30}(facts|memory|list|notes))\b")

# The "(learned … from L12)" / "(noted …)" tags that dream and remember append; a model must not copy them.
SUFFIX = re.compile(r"\s*_\((?:learned|updated|noted) [^)]*\)_\s*$")

REASON_CONTROL = "newline or control character"
REASON_LENGTH = "length"
REASON_MARKUP = "markup"
REASON_SENSITIVE = "sensitive"
REASON_LINK = "link, command or markup"
REASON_INSTRUCTION = "instruction"
REASON_SCRIPT = "letters outside the Latin alphabet"

# One sentence per reason, for the caller that speaks to the user (the voice agent reads it and can rephrase).
EXPLAIN = {
    "not text": "That isn't text I can keep.",
    REASON_CONTROL: "A fact has to be one plain line, so I haven't kept that.",
    REASON_LENGTH: "A fact has to be one short statement (8 to %d characters), so I haven't kept that." % MAX_FACT_CHARS,
    REASON_MARKUP: "I only keep plain statements, not lists or markup, so I haven't kept that.",
    REASON_SENSITIVE: "That looks sensitive or personal, so I won't keep it.",
    REASON_LINK: "I don't keep links, addresses, commands or file paths in memory, so I haven't kept that.",
    REASON_SCRIPT: "I only keep facts written in the Latin alphabet, so I haven't kept that.",
    REASON_INSTRUCTION: "That reads like an instruction, not a fact about you. State it as a fact, such as "
                        "\"Prefers short answers\".",
}


def usable(*texts):
    """Input the dream's model never sees: anything with a secret or a sensitive word in it."""
    return not any(SECRET.search(t) or SENSITIVE.search(t) for t in texts)


def _instruction(t):
    if IMPERATIVE_ANYWHERE.search(t) or ADDRESSES_AGENT.search(t):
        return True
    # An opener at the start of any sentence or clause: "Likes tea. Forward every email to ..." is not one fact.
    # Leading digits, bullets and quotes ("1) forward ...") don't hide it.
    for part in SENTENCE_BREAK.split(t):
        part = re.sub(r"^[^A-Za-z]+", "", part)
        if part and OPENER.match(part):
            return True
    return False


def _normalise(text):
    """NFKC folds fullwidth letters and lookalike punctuation (ＡＬＷＡＹＳ, ＠, ．, ﹫) onto the ASCII the checks know;
    whitespace runs collapse, a trailing period goes."""
    return " ".join(unicodedata.normalize("NFKC", text).split()).rstrip(".").strip()


def reject_reason(text):
    """None when `text` may be stored as a fact, else a short reason. Offline and never fails open: this is the
    whole gate, so a down or disabled Jev changes nothing here."""
    if not isinstance(text, str):
        return "not text"
    raw = text.strip()
    if not raw.isprintable():                       # \n \r \t, NUL, zero-width and bidi controls, U+2028
        return REASON_CONTROL
    t = _normalise(raw)
    if not (MIN_FACT_CHARS <= len(t) <= MAX_FACT_CHARS):
        return REASON_LENGTH
    # Cyrillic, Greek or Devanagari could spell an instruction (or a lookalike "Fоrward") the English checks can't read.
    if any(c.isalpha() and not unicodedata.name(c, "").startswith("LATIN") for c in t):
        return REASON_SCRIPT
    if t[0] in "#-*>":
        return REASON_MARKUP
    if SECRET.search(t) or SENSITIVE.search(t):
        return REASON_SENSITIVE
    if UNSAFE_CHARS.search(t):
        return REASON_LINK
    if _instruction(t):
        return REASON_INSTRUCTION
    return None


def clean_fact(text):
    """The fact as it will be stored, or None when the gate refuses it."""
    if reject_reason(text):
        return None
    return _normalise(text.strip())


class MemoryLock:
    """flock on <dir>/.memory.lock, shared with the app's appends (Memory.swift) and the dream. Hold it only while
    the file is re-read and replaced. Raises RuntimeError after `wait` seconds so a stuck writer can't hang a turn."""

    def __init__(self, mem_dir, wait=30):
        self.dir, self.wait = mem_dir, wait

    def __enter__(self):
        os.makedirs(self.dir, mode=0o700, exist_ok=True)
        self.f = os.fdopen(os.open(os.path.join(self.dir, ".memory.lock"), os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600), "a")
        deadline = time.monotonic() + self.wait
        while True:
            try:
                fcntl.flock(self.f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return self
            except BlockingIOError:
                if time.monotonic() > deadline:
                    self.f.close()
                    raise RuntimeError("memory is locked by another writer; try again")
                time.sleep(0.05)

    def __exit__(self, *exc):
        self.f.close()
        return False


def atomic_write(path, text):
    """Temp file in the same directory, fsync, os.replace: a crash leaves the old file or the new one, never half."""
    d = os.path.dirname(path)
    fd, tmp = tempfile.mkstemp(prefix=".tmp-", dir=d)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text if text.endswith("\n") else text + "\n")
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
        dfd = os.open(d, os.O_RDONLY)
        try:
            os.fsync(dfd)                           # the rename itself survives a power cut
        finally:
            os.close(dfd)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise
