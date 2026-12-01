# Testing and verification

"It builds" proves the code compiles. It doesn't prove the feature works. Use the strongest check that fits the change, and report the ones you couldn't run.

## The gate: `scripts/check`

Run it from the repo root before every commit. It's what the pre-commit hook runs.

| Step | What it catches |
|---|---|
| Python 3.9 compile of `bin/`, `lib/`, `tests/` | Syntax that only works on newer Python, typos |
| `bash -n` / `zsh -n` on shell scripts | Broken installers and wrappers |
| `bin/jarvis-design-tokens --check` | `Theme.swift` out of date with `DESIGN.md`, or `enum Motion` drifted |
| `bin/jarvis-design-lint` | New colour literals, literal font sizes, all caps, unlabeled icon buttons |
| `python3 lib/sync-sensitive.py --check` | The Swift copy of the sensitive list is stale |
| `tests/*_test.py` | Regressions in the safety paths (memory, dream, hooks) |
| `--build` only: `make app` under the build lock | Compile errors, and the warning count for files you touched |

Flags: `--fast` skips the tests, and `--build` adds the Swift build.

## By kind of change

| You changed | Also do |
|---|---|
| A Python CLI | Run the command you changed for real, with the arguments the voice agent will use, and read the output as the agent would. It must be short and speakable. Add a `unittest` for logic that has edge cases. |
| Memory, dream, hooks, approvals | Add or extend a test in `tests/` (temporary `HOME`, no network, no real `claude`). Run `tests/s1_hook_bench.py` when you touch the hook (it has a time budget). |
| Swift UI | Render the gallery and look at the PNG (`docs/UI-UX-QUALITY.md` §6). Add tiles for new states. |
| Swift behaviour | Build, `make install` under the lock, relaunch `/Applications/ClaudeVoice.app` by path, and exercise it. Watch `~/.jarvis/jarvis.log`. |
| Dictation | `ClaudeVoice --dictation-eval <manifest.tsv>` (term accuracy and latency). Compare with the numbers in `plans/v5-dictation.md`. |
| Router, KB, news, Muse | Re-run the matching eval in `claude-voice/macapp/eval/` and put the before and after in the log. |
| `runtime/CLAUDE.md` or the voice permissions | Run a real turn from the workspace (below), and ask a question that exercises the rule you changed. |
| Packaging | `packaging/build.sh` (app only), then check that `dist/Jarvis.app/Contents/Resources/jarvis/` holds the voice `CLAUDE.md`, not the coding guide. |
| Latency or CPU | Measure before and after (`Trace` lines in `jarvis.log`, Activity Monitor, `--warm-check`). Give numbers, not adjectives. |

The app has built-in self-checks (`--edits-check`, `--intent-check`, `--share-check`, `--meeting-check`, `--quality-check`, `--warm-check` and others; grep `main.swift` for `-check"`). Read what one does before you run it. Some need permissions or the network.

## Testing a voice-agent change without speaking

```bash
cd ~/.jarvis/workspace && claude -p "<a question that exercises your rule>" --model haiku --settings voice-settings.json --mcp-config jarvis-mcp.json
```

This runs the same prompt files and permissions the app uses (but not the app's system prompt or ambient context). If it warns that the workspace "has not been trusted", the allow list is being ignored. The user must run `claude` there once, interactively, and accept the dialog. Agents must not accept it for them.

## Reporting

Every log entry and final report ends with:

- **Verified:** what you ran or looked at, with numbers or file paths.
- **Not verified:** what you couldn't check, and why (for example: "no real fn-hold dictation", "animations judged from static frames", "the user's own voice").

An honest "not verified" is worth more than a confident "done".
