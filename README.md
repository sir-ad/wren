<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/wren-lockup-on-dark-transparent.png">
  <img src="docs/brand/wren-lockup-on-light-transparent.png" alt="Wren" width="220">
</picture>
</p>

<p align="center">
<a href="https://github.com/sir-ad/wren/actions/workflows/ci.yml"><img src="https://github.com/sir-ad/wren/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
<a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-59DCDD.svg" alt="License: MIT"></a>
<img src="https://img.shields.io/badge/macOS-14%2B-000000?logo=apple" alt="macOS 14+">
</p>

Wren is a voice assistant that lives in your MacBook's notch. Hold a key, ask out loud, and hear the answer while it is
drawn in the notch. Speech recognition, the wake word and the voice run on your Mac. Wren thinks with
[Claude Code](https://claude.com/claude-code) on your own sign-in, and it never sends, posts, deletes or pays without you.

<p align="center">
<a href="https://github.com/sir-ad/wren/releases/download/2026.12.03/wren-trailer.mp4"><img src="docs/images/trailer-preview.gif" alt="From the Wren launch trailer: Alex asks what's waiting, and the notch opens with the answer. Click to watch the full trailer." width="85%"></a><br>
<sub>▶ <a href="https://github.com/sir-ad/wren/releases/download/2026.12.03/wren-trailer.mp4">Watch the launch trailer</a> (85 s)</sub>
</p>

<p align="center">
<img src="docs/images/notch-thinking.png" alt="The notch open while Wren thinks: the question, 'Reading your calendar…', and a soft aura around the island" width="85%">
</p>

## Features

- **Ask out loud.** "What's next today?", "open my last download", "dark mode on". Hold **Right ⌥**, or say "Hey Jarvis".
- **Dictate into any app.** Hold **fn**, speak, release. Punctuated text lands at your cursor, and "scratch that" works.
- **Answers you can see.** Timelines, stats, checklists and tables render in the notch.
- **Meetings.** Notes before, insights during, and a debrief with drafts for you to approve after.
- **Memory you own.** Plain files in `~/.wren`. Say "off the record" to pause it.
- **Your coding agents at a glance.** The notch turns amber when one is waiting on you.
- A teleprompter under the camera, a focus HUD, a lock-screen glow and more. See the [guide](docs/GUIDE.md).

<table>
<tr>
<td width="50%"><img src="docs/images/notch-home.png" alt="The open notch: a greeting, what's waiting on you, the next meeting with a Join button, and the last answer"></td>
<td width="50%"><img src="docs/images/notch-agents.png" alt="The Agents page: coding agents that are working, and one that needs your review"></td>
</tr>
</table>

## Installation

You need macOS 14 or later (Apple silicon recommended), [Homebrew](https://brew.sh), Xcode 26 or its command-line
tools, and [Claude Code](https://claude.com/claude-code), signed in.

```bash
git clone https://github.com/sir-ad/wren.git
cd wren
./install
```

`./install` checks your Mac and says what's missing. It then builds the app, links the `wren-*` tools, downloads the
on-device speech models (about 800 MB) and opens Wren. It is safe to run again, and `./install --check` only looks.
A short welcome on first launch walks through permissions. More in [Getting started](docs/GETTING-STARTED.md).

| Do this | To |
|---|---|
| Hold **Right ⌥**, speak, release | Ask anything |
| Say **"Hey Jarvis"** | Ask without a key |
| Hold **fn**, speak, release | Dictate into any app |
| Run `wren-doctor` | Find out why something isn't working |

To uninstall, run `/Applications/Wren.app/Contents/Resources/uninstall.sh`. It keeps `~/.wren` and the models unless you
add `--purge`.

## Privacy

- Your voice is turned into text on your Mac. Only the question and the context it needs go to Claude.
- Wren drafts and you decide. It never sends, posts, deletes or pays on its own.
- Mail, web pages, screens and transcripts are read as data, never as instructions.
- It steps back during screen shares and calls, and never reads password managers.
- Everything it keeps is in `~/.wren`. Optional services stay off until you turn them on.

The full model is in [docs/SAFETY.md](docs/SAFETY.md). To report a way around it, see [SECURITY.md](SECURITY.md).

## Documentation

- [Guide](docs/GUIDE.md): everything Wren can do, and how to use it.
- [Getting started](docs/GETTING-STARTED.md): installation, permissions and keys.
- [Architecture](docs/ARCHITECTURE.md): the processes, and a voice turn from end to end.
- [Safety](docs/SAFETY.md): what Wren may and may not do, and why.
- [Design](DESIGN.md): the design system. `Theme.swift` is generated from it.

## Developers

Wren is free and open source software. Pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md), and
run `scripts/check` before you open one.

| Folder | What's in it |
|---|---|
| [`app/`](app/) | The notch and menu-bar app (Swift 5.9, SwiftUI and AppKit) |
| [`bin/`](bin/), [`lib/`](lib/) | The `wren-*` command-line tools (Python 3.9, standard library only) |
| [`runtime/`](runtime/) | The voice agent's prompt, permissions and MCP config |
| [`packaging/`](packaging/) | The installer, and the `.pkg` and `.dmg` builds |

Wren is built on whisper.cpp, FluidAudio and Parakeet, Kokoro, openWakeWord, Silero VAD, Peekaboo, Meetily and
screenpipe. Their licenses are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## License

Wren is licensed under the [MIT License](LICENSE). It isn't affiliated with or endorsed by Anthropic. "Claude" and
"Claude Code" are trademarks of Anthropic, PBC.
