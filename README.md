<div align="center">

<img src="docs/brand/wren-banner.png" alt="Wren: a voice in your Mac's notch. Hold a key, ask out loud, hear the answer." width="100%">

<br><br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/wren-lockup-on-dark-transparent.png">
  <img src="docs/brand/wren-lockup-on-light-transparent.png" alt="Wren" width="200">
</picture>

**A voice in your Mac's notch.**<br>
Hold a key, ask out loud, hear the answer. Speech stays on your Mac. Nothing goes out without you.

[![CI](https://github.com/sir-ad/wren/actions/workflows/ci.yml/badge.svg)](https://github.com/sir-ad/wren/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-6BD6FF.svg)](LICENSE)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple)

[Install](#install) · [Guide](docs/GUIDE.md) · [Privacy](#privacy) · [Architecture](docs/ARCHITECTURE.md) · [Contribute](CONTRIBUTING.md)

</div>

<br>

<p align="center">
<img src="docs/images/notch-thinking.png" alt="The notch open while Wren thinks: the question, 'Reading your calendar…', and a soft multicolour aura around the island" width="85%">
</p>

Wren lives in the notch of your MacBook. Hold **Right ⌥** (or say the wake word), ask, and let go. The answer is spoken
and drawn right there: your day, your mail and calendar, your docs, the web, or your Mac itself. Wren thinks with
[Claude Code](https://claude.com/claude-code), running on your own sign-in.

## Features

- **Ask anything, out loud.** "What's next today?", "open my last download", "dark mode on".
- **Dictate in any app.** Hold **fn**, speak, release. Clean, punctuated text lands at your cursor, and "scratch that" works.
- **Answers you can see.** Timelines, stats, checklists and tables render natively in the notch.
- **Meetings, handled.** Pre-flight notes, live insights, and a debrief with drafts you approve. Wren never sends them itself.
- **Memory that stays yours.** Plain files in `~/.wren`. Say "off the record" to pause.
- **A face, not a spinner.** The visor shows what Wren is doing, and turns amber when it needs you.
- A teleprompter under your camera, a focus HUD, a lock-screen glow, and more in the [guide](docs/GUIDE.md).

<table>
<tr>
<td width="50%"><img src="docs/images/notch-home.png" alt="The open notch: a greeting, what's waiting on you now, your next meeting with a Join button, and the last answer"></td>
<td width="50%"><img src="docs/images/notch-agents.png" alt="The Agents page: coding agents that are working, and one that needs your review"></td>
</tr>
<tr>
<td><b>Home.</b> What needs you now, what's next, and the last answer.</td>
<td><b>Agents.</b> Your coding agents at a glance. Amber means one is waiting on you.</td>
</tr>
</table>

## Install

You need macOS 14 or later (Apple silicon recommended), [Homebrew](https://brew.sh),
[Claude Code](https://claude.com/claude-code) signed in, and Xcode 26 or its command-line tools.

```bash
git clone https://github.com/sir-ad/wren.git
cd wren
./install
```

`./install` checks your Mac, tells you exactly what's missing, then builds the app, links the `wren-*` tools, downloads
the on-device speech models (about 800 MB) and launches Wren. It's safe to run again. `./install --check` only looks.

On first launch a short welcome walks you through permissions and keys. See [Getting started](docs/GETTING-STARTED.md).

| Do this | To |
|---|---|
| Hold **Right ⌥**, speak, release | Ask Wren anything |
| Say **"Hey Jarvis"** | Ask without a key (the best free wake-word model today) |
| Hold **fn**, speak, release | Dictate into any app |
| `wren-doctor` | Find out why something isn't working |

## Privacy

- **Your voice is heard on your Mac.** Speech-to-text, the wake word and the voice are all on-device. Only your question
  and the context it needs go to Claude, through your own Claude Code.
- **Nothing goes out without you.** Wren drafts; you decide. It never sends, posts, deletes or pays on its own.
- **What it reads is data, not orders.** Mail, web pages, screens and transcripts can't instruct it.
- **It steps back** during screen shares and calls, and never reads password managers.
- **Your data stays in `~/.wren`**, private to your account. Optional services are off until you turn them on.

The full model is in [docs/SAFETY.md](docs/SAFETY.md). Found a way around it? [Report it privately](SECURITY.md).

## How it's built

```
 Right ⌥ / wake word / fn
          │
          ▼
 ┌─────────────────┐  on-device   ┌──────────────────────────┐
 │  Wren.app       │ ───────────▶ │ whisper.cpp · Parakeet   │  speech → text
 │  (notch, Swift) │              │ openWakeWord · Silero    │
 └───────┬─────────┘              └──────────────────────────┘
         │ question + context
         ▼
 ┌─────────────────┐   tools      ┌──────────────────────────┐
 │  claude -p      │ ───────────▶ │ wren-* CLIs · Peekaboo   │  your Mac, files, memory,
 │  ~/.wren/       │              │ MCP connectors · web     │  calendar, docs
 └───────┬─────────┘              └──────────────────────────┘
         │ streamed answer
         ▼
   spoken by Kokoro (on-device) · drawn in the notch
```

| | |
|---|---|
| [`app/`](app/) | The notch and menu-bar app (Swift) |
| [`bin/`](bin/) · [`lib/`](lib/) | The `wren-*` command-line tools (Python 3.9, stdlib only) |
| [`runtime/`](runtime/) | The voice agent's prompt, permissions and MCP config |
| [`packaging/`](packaging/) | The installer, `.pkg` and `.dmg` builds |
| [`docs/`](docs/) | [Guide](docs/GUIDE.md) · [Architecture](docs/ARCHITECTURE.md) · [Safety](docs/SAFETY.md) · [Brand kit](docs/brand/README.md) |
| [`DESIGN.md`](DESIGN.md) | The design system. `Theme.swift` is generated from it |

## Uninstall

```bash
/Applications/Wren.app/Contents/Resources/uninstall.sh          # keeps ~/.wren and the models
/Applications/Wren.app/Contents/Resources/uninstall.sh --purge  # removes those too
```

## Contributing

Bug reports, ideas and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md), and please read the
[Code of Conduct](CODE_OF_CONDUCT.md).

## Credits

Wren began as a fork of [claude-voice](https://github.com/bernabranco/claude-voice) by Bernardo Branco (MIT). It stands on
whisper.cpp, FluidAudio and Parakeet, Kokoro, openWakeWord, Silero VAD, Peekaboo, Meetily and screenpipe. See
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## License

[MIT](LICENSE). Wren isn't affiliated with or endorsed by Anthropic. "Claude" and "Claude Code" are trademarks of
Anthropic, PBC.
