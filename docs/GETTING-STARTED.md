# Getting started

After [installing](../README.md#install), this is what the first launch looks like and how to make Wren yours.

## Your first two minutes

On first launch, Wren opens a short welcome:

| | |
|---|---|
| <img src="images/welcome-your-mac.png" alt="Setup check listing what's missing, each with a Copy button for the fix" width="380"> | **Your Mac.** A live check of Claude Code, the speech models and tools, with a one-click copy of the fix for anything missing. |
| <img src="images/welcome-permissions.png" alt="Permission rows for Microphone, Accessibility and Screen recording" width="380"> | **Three permissions, once.** Microphone, Accessibility and Screen recording, each explained. The window notices when you come back from System Settings. |
| <img src="images/welcome-talking.png" alt="Pickers for the talk key and dictation key, and a wake word switch" width="380"> | **How you'll talk.** Choose your talk key, your dictation key, and whether to use the wake word. |
| <img src="images/welcome-about-you.png" alt="Optional fields: your name, company, what it does, Jira site, and your own Jev API key" width="380"> | **About you, optionally.** Your name and work, so answers fit; and, only if you want it, your own Jev key for fact-checking. |

Then come Wren's privacy promises and a 30-second tour of the notch. **Wren menu → Welcome to Wren…** brings the welcome back any time.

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
model. Once you're talking, it also understands its own name ("Wren, what's next?"). A custom "Hey Wren" model would be a welcome contribution. The pretrained openWakeWord models are licensed for non-commercial use; see
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).

## Make it yours

Everything is optional, and you can set it in **Settings → Intelligence**, during the welcome, or with `wren-config`:

```bash
wren-config set work.company "Acme"                       # helps meeting notes and research talk about your work
wren-config set work.atlassianSite yourteam.atlassian.net  # "open ENG-42" jumps straight to the ticket
wren-config set work.jiraProjects "ENG, OPS"
ln -s ~/path/to/your/docs ~/.wren/kb                       # a Markdown knowledge base Wren searches first
wren-jev key                                               # optional: fact-checking with your own Jev key (asks, hidden)
echo "Globex" >> ~/.wren/competitors.txt                   # the radar watches these for news
echo "intranet.example.com" >> ~/.wren/screenpipe-block.txt   # never record these sites in screen memory
```
