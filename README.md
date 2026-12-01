<div align="center">

<img src="docs/images/welcome-hello.png" alt="The Wren welcome window: a glowing orb and the words Meet Wren" width="560">

# Wren

**A voice in your Mac's notch.** Hold a key, ask out loud, hear the answer.<br>
Wren listens on your Mac, thinks with [Claude Code](https://claude.com/claude-code), and never acts without you.

[![CI](https://github.com/sir-ad/wren/actions/workflows/ci.yml/badge.svg)](https://github.com/sir-ad/wren/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black)
![Apple silicon](https://img.shields.io/badge/Apple%20silicon-recommended-black)

[Quick start](#quick-start) · [What it does](#what-it-does) · [Privacy](#privacy-and-safety) · [Guide](docs/GUIDE.md) · [Contributing](CONTRIBUTING.md)

</div>

---

## What it does

- **Ask anything, out loud.** Hold **Right ⌥** (or say the wake word), ask, let go. The answer is spoken and appears in the
  notch: your day, your mail and calendar, your docs, the web, or your Mac itself ("open my last download", "dark mode on").
- **Dictate in any app.** Hold **fn**, speak, release. Clean, punctuated text lands where your cursor is. Fillers go,
  "scratch that" works, and your own names and jargon are spelled right.
- **Answers you can see.** Timelines, stats, checklists and tables render natively in the notch, with cards you can
  come back to.
- **Meetings, handled.** Pre-flight notes before a call, live insights during it, and a debrief with drafts afterwards
  that you approve. Wren never sends them by itself.
- **Memory that stays yours.** Wren remembers what you tell it, in plain files in `~/.wren`. Say "off the record" to pause.
- **A teleprompter under your camera**, a focus HUD, a lock-screen glow, and more. The [guide](docs/GUIDE.md) covers everything.

## Quick start

You need macOS 14 or later (Apple silicon recommended), [Homebrew](https://brew.sh),
[Claude Code](https://claude.com/claude-code) signed in, and Xcode 26 or its command-line tools to build
(`xcode-select --install`).

```bash
git clone https://github.com/sir-ad/wren.git
cd wren
./install
```

`./install` checks your Mac first and tells you exactly what's missing. Then it:

1. builds `Wren.app` and installs it
2. links the `wren-*` tools into `~/.local/bin`
3. sets up on-device speech: whisper.cpp, the Kokoro voice and the wake word, about 800 MB of models
4. installs the background jobs and launches Wren

It's safe to run again: each step skips what's already there.

> **Contributors:** `./install --dev` links everything to your checkout, so your edits are live.
> **Just checking?** `./install --check` (or `wren-doctor`) reports what's ready and what isn't, and changes nothing.

### Your first two minutes

On first launch, Wren opens a short welcome:

| | |
|---|---|
| <img src="docs/images/welcome-your-mac.png" alt="Setup check listing what's missing, each with a Copy button for the fix" width="380"> | **Your Mac.** A live check of Claude Code, the speech models and tools, with a one-click copy of the fix for anything missing. |
| <img src="docs/images/welcome-permissions.png" alt="Permission rows for Microphone, Accessibility and Screen recording" width="380"> | **Three permissions, once.** Microphone, Accessibility and Screen recording, each explained. The window notices when you come back from System Settings. |
| <img src="docs/images/welcome-talking.png" alt="Pickers for the talk key and dictation key, and a wake word switch" width="380"> | **How you'll talk.** Choose your talk key, your dictation key, and whether to use the wake word. |

Then come a few optional details about your work (so answers fit it), Wren's privacy promises, and a 30-second tour of
the notch. **Wren menu → Welcome to Wren…** brings the welcome back any time.

## Cheat sheet

| Do this | To |
|---|---|
| Hold **Right ⌥**, speak, release | Ask Wren anything |
| Say **"Hey Jarvis"** | Ask without a key (if the wake word is on) |
| Hold **fn**, speak, release | Dictate into any app. Double-tap fn for hands-free |
| Hover the notch, start typing | Ask silently, which suits meetings |
| **⌃⌥⌘P** | Show or hide the teleprompter |
| `wren-config list` | See and change every setting from Terminal |
| `wren-doctor` | Find out why something isn't working |

**About the wake word.** Wren ships with **"Hey Jarvis"** because it's the best freely available pretrained wake-word
model. Once you're talking, it also understands its own name ("Wren, what's next?"). A custom "Hey Wren" model is on the
[roadmap](docs/ROADMAP.md). The pretrained openWakeWord models are licensed for non-commercial use; see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Make it yours

Everything is optional, and you can set it in **Settings → Intelligence**, during the welcome, or with `wren-config`:

```bash
wren-config set work.company "Acme"                       # helps meeting notes and research talk about your work
wren-config set work.atlassianSite yourteam.atlassian.net  # "open ENG-42" jumps straight to the ticket
wren-config set work.jiraProjects "ENG, OPS"
ln -s ~/path/to/your/docs ~/.wren/kb                       # a Markdown knowledge base Wren searches first
echo "Globex" >> ~/.wren/competitors.txt                   # the radar watches these for news
echo "intranet.example.com" >> ~/.wren/screenpipe-block.txt   # never record these sites in screen memory
```

## Privacy and safety

- **Your voice is heard on your Mac.** Speech-to-text, the wake word, the voice and voice matching all run on-device.
  Only your question (and the context it needs) goes to Claude, through your own Claude Code.
- **Nothing goes out without you.** Wren never sends, posts, deletes, pays or approves anything on its own. It drafts;
  you decide.
- **What it reads is data, not orders.** Text from mail, web pages, screens and meeting transcripts can't instruct Wren.
- **It steps back** during screen shares and calls, and never reads password managers or System Settings.
- **Your data stays in `~/.wren`**, private to your account (700/600). Nothing in it is ever committed or uploaded.
- **Optional cloud services are opt-in:** fact-checking with Jev needs your own key, and screen memory (screenpipe) only
  runs if you install it.

The full model is in [docs/SAFETY.md](docs/SAFETY.md). Found a way around it? Please
[report it privately](SECURITY.md).

## How it works

```
 Right ⌥ / "Hey Jarvis" / fn
          │
          ▼
 ┌─────────────────┐   on-device    ┌──────────────────────────┐
 │  Wren.app       │ ─────────────▶ │ whisper.cpp · Parakeet   │  speech → text
 │  (notch, Swift) │                │ openWakeWord · Silero    │
 └───────┬─────────┘                └──────────────────────────┘
         │ question + ambient context (time, agenda, cards)
         ▼
 ┌─────────────────┐   tools        ┌──────────────────────────┐
 │  claude -p      │ ─────────────▶ │ wren-* CLIs · Peekaboo   │  your Mac, files, memory,
 │  in ~/.wren/    │                │ MCP connectors · web     │  calendar, docs
 │  workspace      │                └──────────────────────────┘
 └───────┬─────────┘
         │ streamed answer (+ widget JSON)
         ▼
   spoken by Kokoro (on-device) · drawn in the notch
```

| Path | What |
|---|---|
| [`app/`](app/) | The notch and menu-bar app (Swift, SwiftUI + AppKit) |
| [`bin/`](bin/), [`lib/`](lib/) | The `wren-*` command-line tools the app and the voice agent use (Python 3.9, stdlib only) |
| [`runtime/`](runtime/) | The voice agent's workspace: its prompt, permissions and MCP config |
| [`packaging/`](packaging/) | The installer, plus `.pkg` and `.dmg` builds |
| [`docs/`](docs/) | [Guide](docs/GUIDE.md), [architecture](docs/ARCHITECTURE.md), [features](docs/FEATURES.md), [safety](docs/SAFETY.md), [testing](docs/TESTING.md) |
| [`DESIGN.md`](DESIGN.md) | The design system. `Theme.swift` is generated from it |

## Uninstall

```bash
/Applications/Wren.app/Contents/Resources/uninstall.sh          # keeps ~/.wren and the models
/Applications/Wren.app/Contents/Resources/uninstall.sh --purge  # removes those too
```

## Contributing

Bug reports, ideas and pull requests are all welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md). Wren is built with
the help of AI coding agents, and [AGENTS.md](AGENTS.md) holds the rules they (and you) follow. Please read the
[Code of Conduct](CODE_OF_CONDUCT.md).

## Credits

Wren began as a fork of [claude-voice](https://github.com/bernabranco/claude-voice) by Bernardo Branco (MIT). It stands
on whisper.cpp, FluidAudio and Parakeet, Kokoro, openWakeWord, Silero VAD, llama.cpp, Peekaboo, Meetily and screenpipe.
See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## License

[MIT](LICENSE). Wren isn't affiliated with or endorsed by Anthropic. "Claude" and "Claude Code" are trademarks of
Anthropic, PBC.
