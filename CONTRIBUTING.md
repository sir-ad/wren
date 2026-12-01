# Contributing to Wren

Thanks for wanting to help! Wren is a voice-first assistant that lives in your Mac's notch. Contributions of every size
are welcome: a typo fix, a better error message, a new widget, a translation of a prompt, a bug report with good steps.

## Ground rules

- **Be kind.** We follow the [Code of Conduct](CODE_OF_CONDUCT.md).
- **Safety comes first.** Wren never sends, posts, deletes, pays or approves anything on its own, and text it reads
  (mail, pages, screens, transcripts) is data, never instructions. Read [docs/SAFETY.md](docs/SAFETY.md) before you touch
  memory, prompts, hooks, approvals or app control. A pull request that weakens this won't be merged.
- **Privacy is the product.** Never commit personal data, company names, real transcripts, secrets or absolute
  `/Users/<you>` paths. Use `$HOME`, `~` or paths relative to the script.
- **Security bugs** go to [private reporting](SECURITY.md), not public issues.

## Set up a development checkout

You need macOS 14 or later (Apple silicon recommended), Xcode 26 or its command-line tools (the app builds against the
macOS 26 SDK and runs on 14 and later), [Homebrew](https://brew.sh) and [Claude Code](https://claude.com/claude-code), signed in.

```bash
git clone https://github.com/sir-ad/wren.git
cd wren
./install --dev        # links the CLIs and workspace to this checkout, builds the app, opens onboarding
scripts/install-hooks  # pre-commit runs the fast checks
```

`./install --dev` is safe to run again. `wren-doctor` tells you what's missing and how to fix it.

## The layout

| Path | What | Language |
|---|---|---|
| `app/macapp/` | The notch and menu-bar app | Swift 5.9, SwiftUI + AppKit |
| `bin/`, `lib/` | The `wren-*` command-line tools and their shared helpers | Python 3.9 (stdlib only), a little shell and Node |
| `runtime/` | The voice agent's workspace: prompt, permissions, MCP config | Markdown, JSON |
| `packaging/` | Installer, `.pkg` and `.dmg` builds | Shell |
| `docs/` | Architecture, features, safety, testing, design quality | Markdown |
| `DESIGN.md` | The design system. `Theme.swift` is generated from it | Markdown |

Start with [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), then the feature you care about in
[docs/FEATURES.md](docs/FEATURES.md).

## Making a change

1. **Open or find an issue** for anything bigger than a small fix, so we can agree on the approach first.
2. **Branch** from `main`: `git switch -c fix/dictation-paste`.
3. **Read before you write.** Find the code that already does something similar and follow it. New behaviour goes in a
   new file. Touch the big files (`main.swift`, `NotchHUD.swift`) only to wire it in.
4. **Follow the standards** in [docs/CODING-STANDARDS.md](docs/CODING-STANDARDS.md):
   - Python runs on macOS's `/usr/bin/python3` (3.9): no `match`, no 3.10+ syntax, stdlib only.
   - Swift colours, sizes and type come from `Theme.swift` tokens. To add one, edit `DESIGN.md` and run
     `bin/wren-design-tokens`.
   - No polling loops, and nothing animates while it's hidden.
   - Every control has an accessibility label, a hit area of at least 24 pt and a keyboard path.
5. **Check it:**

   ```bash
   scripts/check           # syntax, tokens, design lint, tests
   scripts/check --build   # the same, plus a build of the app
   ```

   For UI, render every state and look at it:
   `app/macapp/Wren.app/Contents/MacOS/Wren --island-gallery --png /tmp/gallery.png --scale 2`.
6. **Commit** in small, logical steps. Messages are `<area>: <what changed, in user-visible words>`, for example
   `dictation: keep the clipboard when paste fails`.
7. **Open a pull request** and fill in the template, including what you **couldn't** verify.

## Working with AI coding agents

Wren is built with coding agents, and you're welcome to use them. [AGENTS.md](AGENTS.md) holds the rules every agent
reads (Claude Code reads it through `CLAUDE.md`). You're responsible for what your agent writes: review the diff, run the
checks, and look at the UI before you open the pull request.

## Licensing of contributions

By contributing, you agree that your contribution is licensed under the [MIT License](LICENSE), the same as the project.
