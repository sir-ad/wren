# app/ — the Wren notch app

The Swift menu-bar and notch app at the heart of Wren. For installing and using Wren, see the [top-level README](../README.md).

| Path | What |
|---|---|
| `macapp/Sources/Wren/` | The app (SwiftUI + AppKit, Swift 5.9 tools, macOS 14+). The file map is in [AGENTS.md](AGENTS.md). |
| `macapp/build.sh`, `Makefile` | Build `macapp/Wren.app` (`make app`) or build and install it to `/Applications` (`make install`) |
| `macapp/eval/` | Offline evaluation scripts for dictation, the router, Muse and knowledge-base search |
| `talk`, `voice.py`, `setup.sh` | The original terminal voice loop from claude-voice (press Enter to talk). It still works on its own. |

## Build and look at it

```bash
make app                                   # → macapp/Wren.app
macapp/Wren.app/Contents/MacOS/Wren --island-gallery --png /tmp/notch.png --scale 2   # every notch state
macapp/Wren.app/Contents/MacOS/Wren --welcome-gallery /tmp/welcome                    # every welcome page
```

Building needs the macOS 26 SDK (Xcode 26 or its command-line tools); the app runs on macOS 14 and later.
Before you open a pull request, run `../scripts/check --build`.

## Origin

Wren's app began as a fork of [claude-voice](https://github.com/bernabranco/claude-voice) by Bernardo Branco, a
push-to-talk voice loop for Claude Code. That code is under the MIT License; its notice is in [LICENSE](LICENSE) and
must stay with it.
