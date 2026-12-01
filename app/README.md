# claude-voice

Talk to [Claude Code](https://claude.com/claude-code), hear it answer.
Push-to-talk voice loop: mic → speech-to-text → `claude -p` (headless,
conversation continues) → text-to-speech → speakers.

**Free by default**: speech-to-text runs locally via
[whisper.cpp](https://github.com/ggerganov/whisper.cpp), text-to-speech uses
macOS's built-in voices. No API audio costs — the only spend is your Claude
plan usage, same as typing.

Two frontends share the same engines:

- **`./talk`** — terminal loop: press ENTER to record, ENTER to send.
- **`macapp/`** — native menu-bar app: hold **Right ⌥ (Option)** from *any*
  app to talk, release to send. A Jarvis-style soundwave HUD floats above
  your dock, driven by real audio levels — your mic while you speak, the
  synthesized voice while it answers.

## Requirements

- macOS 13+ (Apple Silicon or Intel)
- [Claude Code](https://claude.com/claude-code) installed and logged in (`claude` on your PATH)
- [Homebrew](https://brew.sh) for whisper.cpp: `brew install whisper-cpp`
- Python 3.10+ (terminal frontend only)

## Terminal frontend

```bash
git clone https://github.com/bernabranco/claude-voice.git
cd claude-voice
brew install whisper-cpp
./setup.sh        # venv + audio deps + whisper model (~142MB)
./talk
```

- **ENTER** — start recording · **ENTER** again — stop & send
- **t** followed by text — type a turn instead of speaking
- **r** — replay the last spoken answer
- **q** — quit

Claude Code runs in the directory you launch `./talk` from (override with
`VOICE_PROJECT_DIR`). Each run is one continuing conversation, so follow-ups
work.

### Config (env vars)

| Var | Default | Purpose |
|---|---|---|
| `VOICE_TTS_ENGINE` | `say` | `say` (free) or `openai` (needs API key) |
| `VOICE_STT_ENGINE` | `auto` | `auto`, `local`, or `openai` |
| `VOICE_SAY_VOICE` | system voice | macOS voice (list: `say -v '?'`) |
| `VOICE_TTS_VOICE` | `nova` | OpenAI TTS voice (engine=openai only) |
| `VOICE_WHISPER_MODEL` | `models/ggml-base.en.bin` | whisper.cpp model path |
| `OPENAI_API_KEY` | — | only for the openai engines |
| `VOICE_PROJECT_DIR` | dir you ran `./talk` from | repo Claude Code works in |
| `VOICE_CLAUDE_ARGS` | — | extra CLI args, e.g. `--permission-mode acceptEdits` |

## Menu-bar app

```bash
make install   # builds ClaudeVoice.app and installs it to /Applications
```

(Requires the Xcode toolchain: `xcode-select --install`.)

First run: grant **Microphone** + **Accessibility** access (System Settings →
Privacy & Security), then relaunch — the global hotkey needs Accessibility to
be seen from other apps.

- Hold **Right ⌥** anywhere, speak, release to send. The reply is read aloud.
- Pressing the hotkey while it's speaking interrupts it (barge-in).
- The menu shows state + the last exchange, Copy Last Reply, New
  Conversation, and a project-directory picker (Claude Code runs there).
- HUD: red + mic-reactive while recording, cyan while transcribing /
  thinking / speaking, amplitude driven by the real audio.

## Notes

- Headless runs use your default Claude Code permissions — tools that would
  prompt in interactive mode may be blocked. Loosen with
  `VOICE_CLAUDE_ARGS="--permission-mode acceptEdits"` if you want it editing
  files by voice.
- Better transcription: swap in a bigger whisper model —
  `curl -L -o models/ggml-small.en.bin https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.en.bin`
  then set `VOICE_WHISPER_MODEL`.
- Nicer free voices: System Settings → Accessibility → Spoken Content →
  System Voice → Manage Voices — download an enhanced/premium voice.
- The OpenAI engines (whisper-1 STT ≈ $0.006/min, tts-1 TTS ≈ $0.005/reply)
  are opt-in alternatives if you prefer cloud quality over local-free.

## License

MIT — see [LICENSE](LICENSE). Not affiliated with Anthropic; "Claude" is a
trademark of Anthropic, PBC. This is a community tool that drives your own
locally installed Claude Code.
