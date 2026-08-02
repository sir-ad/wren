#!/usr/bin/env python3
"""claude-voice — talk to Claude Code, hear it answer.

Loop:  ENTER → record mic → ENTER → STT → `claude -p` (headless, session
continues within this run) → TTS → speakers.

Engines (free by default):
  TTS   macOS `say` (free, offline, instant) — or OpenAI tts-1 (paid, nicer)
  STT   whisper.cpp (free, local, auto-used when installed) — or OpenAI whisper-1

Config (env vars, all optional):
  VOICE_TTS_ENGINE    "say" (default) | "openai"
  VOICE_STT_ENGINE    "auto" (default: local whisper.cpp if available, else
                      openai) | "local" | "openai"
  VOICE_SAY_VOICE     macOS voice name for `say` (default: system voice;
                      list with  say -v '?')
  VOICE_TTS_VOICE     OpenAI TTS voice when engine=openai (default: nova)
  VOICE_WHISPER_MODEL path to a whisper.cpp ggml model (default:
                      ./models/ggml-base.en.bin next to this script)
  OPENAI_API_KEY      only needed if an openai engine is used
  VOICE_PROJECT_DIR   working directory for Claude Code (default: the
                      directory you launched ./talk from)
  VOICE_MODEL_STT     OpenAI transcription model (default: whisper-1)
  VOICE_CLAUDE_ARGS   extra args appended to the claude CLI call, space-split
                      (e.g. "--permission-mode acceptEdits")

Controls at the prompt:
  ENTER  start/stop recording       t<text>  type instead of talking
  r      replay the last answer     q        quit
"""

from __future__ import annotations

import json
import os
import queue
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

try:
    import numpy as np
    import sounddevice as sd
    import soundfile as sf
except ImportError:
    sys.exit("Missing deps — run:  ./setup.sh   (creates .venv and installs them)")

import urllib.request

SAMPLE_RATE = 16_000
MAX_TTS_CHARS = 1_500  # speak at most this much; the rest stays on screen
SCRIPT_DIR = Path(__file__).resolve().parent

VOICE_PROMPT = (
    "You are being used through a VOICE interface: the user spoke this message and "
    "will HEAR your reply read aloud by text-to-speech. Answer concisely in plain "
    "spoken prose — no markdown, no headers, no code blocks unless explicitly asked "
    "(and then keep them tiny). Lead with the outcome in one or two sentences. "
    "If the task will take a while, still do it fully, then summarize what happened."
)

PROJECT_DIR = Path(
    os.environ.get("VOICE_PROJECT_DIR")
    or os.environ.get("VOICE_CALLER_PWD")
    or str(Path.home())
).expanduser()
TTS_ENGINE = os.environ.get("VOICE_TTS_ENGINE", "say")
STT_ENGINE = os.environ.get("VOICE_STT_ENGINE", "auto")
SAY_VOICE = os.environ.get("VOICE_SAY_VOICE", "")
TTS_VOICE = os.environ.get("VOICE_TTS_VOICE", "nova")
STT_MODEL = os.environ.get("VOICE_MODEL_STT", "whisper-1")
WHISPER_MODEL = Path(
    os.environ.get("VOICE_WHISPER_MODEL", str(SCRIPT_DIR / "models/ggml-base.en.bin"))
).expanduser()
EXTRA_CLAUDE_ARGS = os.environ.get("VOICE_CLAUDE_ARGS", "").split()

_openai_key: str | None = None


def openai_key() -> str:
    """Resolve the OpenAI key lazily — only needed when an openai engine runs."""
    global _openai_key
    if _openai_key:
        return _openai_key
    key = os.environ.get("OPENAI_API_KEY", "").strip()
    if not key:
        sys.exit(
            "No OPENAI_API_KEY set. "
            "Needed only for the openai TTS/STT engines — the free engines "
            "(say + local whisper.cpp) don't require it."
        )
    _openai_key = key
    return key


def local_whisper_bin() -> str | None:
    return shutil.which("whisper-cli") or shutil.which("whisper-cpp")


def resolve_stt_engine() -> str:
    if STT_ENGINE == "openai":
        return "openai"
    have_local = local_whisper_bin() and WHISPER_MODEL.exists()
    if STT_ENGINE == "local":
        if not have_local:
            sys.exit(
                f"VOICE_STT_ENGINE=local but whisper.cpp or the model is missing.\n"
                f"  binary: {local_whisper_bin() or 'not found (brew install whisper-cpp)'}\n"
                f"  model:  {WHISPER_MODEL} {'(ok)' if WHISPER_MODEL.exists() else '(missing — run ./setup.sh)'}"
            )
        return "local"
    return "local" if have_local else "openai"


# ── audio ─────────────────────────────────────────────────────────────────────

def record_until_enter() -> np.ndarray | None:
    """Record from the default mic until the user presses ENTER."""
    frames: queue.Queue[np.ndarray] = queue.Queue()

    def cb(indata, _frames, _time, status):
        if status:
            print(f"  [mic] {status}", file=sys.stderr)
        frames.put(indata.copy())

    try:
        with sd.InputStream(samplerate=SAMPLE_RATE, channels=1, dtype="float32", callback=cb):
            print("  🔴 recording — press ENTER to stop")
            input()
    except sd.PortAudioError as e:
        print(f"  mic error: {e} (mic permission for your terminal?)")
        return None

    chunks = []
    while not frames.empty():
        chunks.append(frames.get())
    if not chunks:
        return None
    audio = np.concatenate(chunks)
    if len(audio) < SAMPLE_RATE // 2:  # <0.5s = accidental tap
        print("  (too short, ignored)")
        return None
    return audio


def play(path: str) -> None:
    subprocess.run(["afplay", path], check=False)


def write_wav(audio: np.ndarray) -> str:
    with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as f:
        wav_path = f.name
    sf.write(wav_path, audio, SAMPLE_RATE)
    return wav_path


# ── STT ──────────────────────────────────────────────────────────────────────

def transcribe_local(audio: np.ndarray) -> str:
    wav_path = write_wav(audio)
    try:
        cmd = [local_whisper_bin(), "-m", str(WHISPER_MODEL), "-f", wav_path,
               "--no-timestamps", "--no-prints"]
        if not WHISPER_MODEL.name.endswith(".en.bin"):
            cmd += ["-l", "auto"]  # multilingual model: detect the language
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
    finally:
        os.unlink(wav_path)
    if out.returncode != 0:
        raise RuntimeError((out.stderr or "whisper.cpp failed").strip()[:200])
    return " ".join(out.stdout.split()).strip()


def transcribe_openai(audio: np.ndarray) -> str:
    wav_path = write_wav(audio)
    wav_bytes = Path(wav_path).read_bytes()
    os.unlink(wav_path)
    boundary = "claudevoiceboundary"
    body = b"".join([
        f"--{boundary}\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\n{STT_MODEL}\r\n".encode(),
        f"--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\n"
        f"Content-Type: audio/wav\r\n\r\n".encode(),
        wav_bytes,
        f"\r\n--{boundary}--\r\n".encode(),
    ])
    req = urllib.request.Request(
        "https://api.openai.com/v1/audio/transcriptions",
        data=body,
        headers={
            "Authorization": f"Bearer {openai_key()}",
            "Content-Type": f"multipart/form-data; boundary={boundary}",
        },
    )
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.load(r)["text"].strip()


def transcribe(audio: np.ndarray, engine: str) -> str:
    return transcribe_local(audio) if engine == "local" else transcribe_openai(audio)


# ── TTS ──────────────────────────────────────────────────────────────────────

def speak_say(text: str) -> None:
    cmd = ["say"]
    if SAY_VOICE:
        cmd += ["-v", SAY_VOICE]
    subprocess.run([*cmd, text], check=False)


def speak_openai(text: str) -> str | None:
    """TTS to a temp mp3, play it, return the mp3 path (cached for replay)."""
    req = urllib.request.Request(
        "https://api.openai.com/v1/audio/speech",
        data=json.dumps({"model": "tts-1", "voice": TTS_VOICE, "input": text}).encode(),
        headers={"Authorization": f"Bearer {openai_key()}", "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            mp3 = r.read()
    except Exception as e:  # noqa: BLE001 — never crash the loop over TTS
        print(f"  (tts failed: {e})")
        return None
    fd, path = tempfile.mkstemp(suffix=".mp3")
    with os.fdopen(fd, "wb") as f:
        f.write(mp3)
    play(path)
    return path


def speak(text: str) -> str | None:
    """Speak `text`; returns an mp3 path only for the openai engine."""
    clipped = text[:MAX_TTS_CHARS]
    if TTS_ENGINE == "openai":
        return speak_openai(clipped)
    speak_say(clipped)
    return None


# ── Claude Code ──────────────────────────────────────────────────────────────

def ask_claude(text: str, first_turn: bool) -> str:
    cmd = ["claude", "-p", text, "--append-system-prompt", VOICE_PROMPT, *EXTRA_CLAUDE_ARGS]
    if not first_turn:
        cmd.insert(2, "--continue")
    print("  🤔 Claude Code is working…")
    try:
        out = subprocess.run(
            cmd, cwd=PROJECT_DIR, capture_output=True, text=True, timeout=1800,
        )
    except subprocess.TimeoutExpired:
        return "That took longer than thirty minutes, so I stopped waiting. Check the session in a terminal."
    if out.returncode != 0:
        err = (out.stderr or out.stdout or "").strip()
        return f"Claude Code returned an error: {err[:300]}" if err else "Claude Code returned an unknown error."
    return out.stdout.strip() or "Claude Code finished but returned no text."


# ── main loop ────────────────────────────────────────────────────────────────

def main() -> None:
    stt = resolve_stt_engine()
    stt_label = "whisper.cpp (local, free)" if stt == "local" else "OpenAI whisper-1"
    tts_label = f"say ({SAY_VOICE or 'system voice'}, free)" if TTS_ENGINE != "openai" else f"OpenAI tts-1 ({TTS_VOICE})"
    print(f"claude-voice · project: {PROJECT_DIR}")
    print(f"  stt: {stt_label} · tts: {tts_label}")
    print("ENTER = talk · t<text> = type · r = replay · q = quit\n")
    first_turn = True
    last_reply: str | None = None
    last_mp3: str | None = None

    while True:
        try:
            choice = input("▶ ENTER to talk (t/r/q): ").strip()
        except (EOFError, KeyboardInterrupt):
            print()
            break

        if choice == "q":
            break
        if choice == "r":
            if last_mp3 and Path(last_mp3).exists():
                play(last_mp3)
            elif last_reply:
                speak(last_reply)
            else:
                print("  (nothing to replay)")
            continue
        if choice.startswith("t") and len(choice) > 1:
            text = choice[1:].strip()
        elif choice == "":
            audio = record_until_enter()
            if audio is None:
                continue
            print("  📝 transcribing…")
            try:
                text = transcribe(audio, stt)
            except Exception as e:  # noqa: BLE001
                print(f"  (stt failed: {e})")
                continue
            if not text:
                print("  (heard nothing)")
                continue
            print(f"  🗣  “{text}”")
        else:
            print("  (ENTER, t<text>, r, or q)")
            continue

        reply = ask_claude(text, first_turn)
        first_turn = False
        print(f"\n  💬 {reply}\n")
        last_reply = reply
        last_mp3 = speak(reply)


if __name__ == "__main__":
    main()
