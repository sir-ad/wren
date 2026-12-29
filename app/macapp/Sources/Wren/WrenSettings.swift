// Wren settings: one registry for every user-facing knob.
//
// Each setting lives where it always did (UserDefaults, domain io.github.sir-ad.wren), so the code that reads
// it is unchanged. This file only describes them: title, help, section, type, default, and how far a
// non-interactive caller (Claude itself, via `wren-config`) may change it. Three things read the registry:
//   • the Settings window (SettingsWindow.swift)
//   • `wren-config` (bin/), through the schema exported to ~/.wren/config-schema.json at launch
//   • AppDelegate.applySetting, which reconciles live state after any change (window, menu or CLI)

import AppKit
import AVFoundation

enum SettingSection: String, CaseIterable, Identifiable {
    case general = "General"
    case voice = "Voice & Persona"
    case listening = "Listening"
    case dictation = "Dictation & Writing"
    case meetings = "Meetings"
    case visuals = "Notch & Visuals"
    case teleprompter = "Teleprompter"
    case intelligence = "Intelligence"
    case agents = "Background Agents"
    case files = "Files & Data"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .voice: return "waveform"
        case .listening: return "ear"
        case .dictation: return "keyboard"
        case .meetings: return "person.2.wave.2"
        case .visuals: return "sparkles"
        case .teleprompter: return "text.alignleft"
        case .intelligence: return "brain"
        case .agents: return "clock.arrow.circlepath"
        case .files: return "folder"
        }
    }
    var slug: String {
        switch self {
        case .general: return "general"
        case .voice: return "voice"
        case .listening: return "listening"
        case .dictation: return "dictation"
        case .meetings: return "meetings"
        case .visuals: return "visuals"
        case .teleprompter: return "teleprompter"
        case .intelligence: return "intelligence"
        case .agents: return "agents"
        case .files: return "files"
        }
    }
}

/// A stored value. Kept to the four plist types the existing readers use.
enum SettingValue: Equatable {
    case bool(Bool), int(Int), double(Double), string(String)

    var any: Any {
        switch self { case .bool(let v): return v; case .int(let v): return v; case .double(let v): return v; case .string(let v): return v }
    }
    var display: String {
        switch self {
        case .bool(let v): return v ? "on" : "off"
        case .int(let v): return String(v)
        case .double(let v): return v == v.rounded() ? String(Int(v)) : String(v)
        case .string(let v): return v
        }
    }
}

struct SettingOption: Identifiable, Hashable {
    let value: String       // as stored (Int choices use their decimal string)
    let label: String
    var id: String { value }
}

enum SettingKind {
    case toggle
    case choice(() -> [SettingOption])          // stored as String
    case intChoice([SettingOption])             // stored as Int
    case number(min: Double, max: Double, step: Double, unit: String)   // stored as Double
    case text(placeholder: String)
}

/// How far `wren-config` may go when it isn't run by you at a terminal (Claude runs it with no TTY).
enum SettingGuard: String {
    case open          // anyone may change it
    case offOnly       // anyone may turn it off; turning it on needs you (it widens what Wren sees or sends)
    case locked        // only you, in the Settings window or at a terminal (it widens what Wren may do)
}

struct WrenSetting: Identifiable {
    let key: String
    let section: SettingSection
    let title: String
    let help: String
    let kind: SettingKind
    let defaultValue: SettingValue
    var guardLevel: SettingGuard = .open
    /// Also searched, so "glow", "sir" or "opus" find the right row.
    var keywords: String = ""
    var id: String { key }

    var options: [SettingOption] {
        switch kind {
        case .choice(let f): return f()
        case .intChoice(let o): return o
        default: return []
        }
    }
}

enum WrenSettings {
    static let changed = Notification.Name("WrenSettingChanged")       // object: key (String) or nil = many
    static let externalChange = "io.github.sir-ad.wren.config.changed"              // posted by wren-config
    static let openRequest = "io.github.sir-ad.wren.config.open"                    // `wren-config open [section]`
    static var schemaPath: String { NSString(string: "~/.wren/config-schema.json").expandingTildeInPath }

    private static let d = UserDefaults.standard

    // MARK: The registry

    static let all: [WrenSetting] = [
        // General
        .init(key: "killSwitch", section: .general, title: "Kill switch: Wren off",
              help: "Stops listening, speaking, Muse and background Claude until turned back on (⌃⌥⌘K).",
              kind: .toggle, defaultValue: .bool(false), keywords: "off disable stop power"),
        .init(key: "voiceModel", section: .general, title: "Answer model",
              help: "Sonnet is noticeably faster for voice turns; Opus is smarter but slower.",
              kind: .choice { [SettingOption(value: "sonnet", label: "Sonnet (faster)"),
                               SettingOption(value: "opus", label: "Opus (smarter, slower)")] },
              defaultValue: .string("sonnet"), keywords: "smart smarter claude opus sonnet"),
        .init(key: "brains.escalate", section: .general, title: "Think deeper when it's worth it",
              help: "Auto: a hard question (analysis, planning, code you selected, \"think hard\", or \"that's wrong\") goes to Opus for that one turn, then back to Sonnet. The conversation carries on.",
              kind: .choice { [SettingOption(value: "auto", label: "Auto"),
                               SettingOption(value: "never", label: "Never")] },
              defaultValue: .string("auto"), keywords: "opus escalate deeper smart think hard"),
        .init(key: "modelRouter", section: .general, title: "Model router (experimental, logging only)",
              help: "Only records which lane it would pick to ~/.wren/state/router.jsonl. It doesn't change how your requests are answered yet.",
              kind: .choice { [SettingOption(value: "auto", label: "Auto (cheapest capable)"),
                               SettingOption(value: "sonnet", label: "Always Sonnet")] },
              defaultValue: .string("auto"), keywords: "router model cheap sonnet cost experimental"),
        .init(key: "autonomous", section: .general, title: "Act without asking (auto mode)",
              help: "Routine actions are approved automatically. Irreversible ones still wait for you.",
              kind: .toggle, defaultValue: .bool(true), guardLevel: .locked, keywords: "autonomy permission approve"),
        .init(key: SafetyGate.externalLiveKey, section: .general, title: "Let other apps control this Mac",
              help: "Coding tools connected through wren-mcp may click and type here. Off: they can only look and do dry runs. Risky steps are refused either way.",
              kind: .toggle, defaultValue: .bool(false), guardLevel: .locked, keywords: "mcp live codex cursor external agent control"),
        .init(key: "projectDir", section: .general, title: "Claude project folder",
              help: "Where Claude Code runs, so its CLAUDE.md and permissions apply.",
              kind: .text(placeholder: "~/Projects/wren"), defaultValue: .string(NSHomeDirectory()),
              guardLevel: .locked, keywords: "cwd workspace directory"),
        .init(key: "claudeArgs", section: .general, title: "Extra Claude CLI arguments",
              help: "Appended to every `claude` run, e.g. --permission-mode acceptEdits.",
              kind: .text(placeholder: "--permission-mode acceptEdits"), defaultValue: .string(""),
              guardLevel: .locked, keywords: "flags cli"),

        // Voice & persona
        .init(key: "voiceId", section: .voice, title: "Voice",
              help: "Natural voices run on this Mac (Kokoro). System voices are the fallback.",
              kind: .choice(voiceOptions), defaultValue: .string(""), keywords: "tts speech george kokoro"),
        .init(key: "voiceFX", section: .voice, title: "Voice effects",
              help: "High-pass, presence lift and a touch of room reverb for the crisp \"in the suit\" sound.",
              kind: .toggle, defaultValue: .bool(true), keywords: "reverb fx sound chain"),
        .init(key: "persona.address", section: .voice, title: "How Wren addresses you",
              help: "Your first name (used sparingly), \"sir\" (now and then), or nothing.",
              kind: .choice { [SettingOption(value: "name", label: "First name"),
                               SettingOption(value: "sir", label: "Sir"),
                               SettingOption(value: "none", label: "Nothing")] },
              defaultValue: .string("name"), keywords: "sir call me"),
        .init(key: "persona.name", section: .voice, title: "Your name",
              help: "The name Wren uses for you.",
              kind: .text(placeholder: "First name"),
              defaultValue: .string(NSFullUserName().split(separator: " ").first.map(String.init) ?? ""), keywords: "call me"),
        .init(key: "persona.wit", section: .voice, title: "Wit",
              help: "0 = straight, 1 = a dry remark now and then, 2 = more wit.",
              kind: .intChoice([SettingOption(value: "0", label: "Straight"),
                                SettingOption(value: "1", label: "Dry, now and then"),
                                SettingOption(value: "2", label: "Witty")]),
              defaultValue: .int(1), keywords: "jokes funny humour humor"),
        .init(key: "persona.length", section: .voice, title: "Answer length",
              help: "Short is at most two spoken sentences.",
              kind: .choice { [SettingOption(value: "short", label: "Short"),
                               SettingOption(value: "detailed", label: "Detailed")] },
              defaultValue: .string("short"), keywords: "verbose long brief"),
        .init(key: "briefing.spoken", section: .voice, title: "Spoken morning briefing",
              help: "Wren says your first meetings and what's waiting the first time you're back in the morning. Off: the same briefing arrives as a card. Never spoken in a meeting, a call or a share.",
              kind: .toggle, defaultValue: .bool(false), keywords: "morning brief"),
        .init(key: "speakInMeetings", section: .voice, title: "Speak replies during meetings",
              help: "Off: during a call, answers appear silently in the notch.",
              kind: .toggle, defaultValue: .bool(false), keywords: "silent call"),

        // Listening
        .init(key: "pttIndex", section: .listening, title: "Push-to-talk key",
              help: "Hold it, speak, release.",
              kind: .intChoice(Config.pttOptions.enumerated().map { SettingOption(value: String($0.offset), label: $0.element.name) }),
              defaultValue: .int(0), keywords: "hotkey ptt option command"),
        .init(key: "wakeWord", section: .listening, title: "Listen for \u{201C}Hey Jarvis\u{201D}",
              help: "On-device wake word. Nothing is recorded or sent until you say it.",
              kind: .toggle, defaultValue: .bool(true), guardLevel: .offOnly, keywords: "wake word hey hands-free mic"),
        .init(key: "wake.spotter", section: .listening, title: "Also spot \u{201C}Jarvis\u{201D} in speech",
              help: "A second, on-device recogniser that catches the name at a normal speaking volume.",
              kind: .toggle, defaultValue: .bool(true), guardLevel: .offOnly, keywords: "wake spotter"),
        .init(key: "attentionMode", section: .listening, title: "Keep listening after answers",
              help: "Follow up without the wake word. Only your trained voice counts.",
              kind: .toggle, defaultValue: .bool(true), guardLevel: .offOnly, keywords: "follow up conversation attention"),
        .init(key: "attentionSeconds", section: .listening, title: "Follow-up window",
              help: "How long Wren keeps listening for your voice after an answer.",
              kind: .number(min: 15, max: 600, step: 15, unit: "s"), defaultValue: .double(180), keywords: "attention timeout"),
        .init(key: "echoCancel", section: .listening, title: "Echo cancellation",
              help: "Lets you talk over Wren while it speaks.",
              kind: .toggle, defaultValue: .bool(true), keywords: "barge interrupt aec"),
        .init(key: "vernacular", section: .listening, title: "Understand Hindi and Hinglish",
              help: "Voice commands auto-detect English or Hindi. Dictation stays English-first for speed.",
              kind: .toggle, defaultValue: .bool(true), keywords: "hindi language multilingual"),
        .init(key: "turn.fastSTT", section: .listening, title: "Fast speech recognition for questions",
              help: "Parakeet hears your question in about 60 ms when it's sure of every word; Whisper takes over otherwise and after Hindi.",
              kind: .toggle, defaultValue: .bool(true), keywords: "parakeet whisper speed latency stt transcription"),

        // Dictation & writing
        .init(key: "dictKey", section: .dictation, title: "Dictation key",
              help: "Hold it in any app to dictate; double-tap for hands-free.",
              kind: .choice { FnMonitor.Key.all.map { SettingOption(value: $0.name, label: $0.name) } },
              defaultValue: .string("fn"), keywords: "globe fn hotkey"),
        .init(key: "polishDictation", section: .dictation, title: "Polish dictation",
              help: "Fixes grammar, punctuation and speech-recognition slips without changing meaning.",
              kind: .toggle, defaultValue: .bool(true), keywords: "grammar cleanup"),
        .init(key: "whisperModel", section: .dictation, title: "Fallback speech model",
              help: "whisper-cli model used when the resident large-v3-turbo server isn't available.",
              kind: .choice(whisperOptions), defaultValue: .string(Config.modelsDir + "/ggml-base.en.bin"),
              keywords: "whisper stt transcription"),
        .init(key: "dictation.engine", section: .dictation, title: "Dictation speech engine",
              help: "Parakeet runs on the Neural Engine (about 60 ms a phrase, downloaded once, ~480 MB). Whisper is the slower fallback.",
              kind: .choice { [SettingOption(value: "parakeet", label: "Parakeet (fast)"),
                               SettingOption(value: "whisper", label: "Whisper (fallback)")] },
              defaultValue: .string("parakeet"), keywords: "parakeet whisper speech recognition asr fast latency"),
        .init(key: "dictation.boost", section: .dictation, title: "Boost your names and terms",
              help: "Listens for the words in your vocabulary (Wren, Acme, your team) so Parakeet gets them right. Needs a small extra model (about 106 MB, downloaded once).",
              kind: .toggle, defaultValue: .bool(true), keywords: "vocabulary boost names jargon keyword spotting ctc parakeet accuracy"),
        .init(key: "dictation.hybrid", section: .dictation, title: "Second opinion on unsure phrases",
              help: "When Parakeet is unsure of a phrase, Whisper (primed with your vocabulary) re-checks it in the background and wins only if it finds one of your terms. Never delays the text.",
              kind: .toggle, defaultValue: .bool(true), keywords: "whisper fallback confidence hybrid vocabulary"),
        .init(key: "dictation.mode", section: .dictation, title: "Dictation style",
              help: "Auto picks casual, formal or prompt from the app you type into. Verbatim skips the clean-up model.",
              kind: .choice { [SettingOption(value: "auto", label: "Auto (by app)"), SettingOption(value: "casual", label: "Casual"),
                               SettingOption(value: "formal", label: "Formal"), SettingOption(value: "plain", label: "Plain"),
                               SettingOption(value: "prompt", label: "Prompt (for Claude and terminals)"),
                               SettingOption(value: "verbatim", label: "Verbatim (no clean-up)")] },
              defaultValue: .string("auto"), keywords: "style register casual formal prompt verbatim mode"),
        .init(key: "dictation.readField", section: .dictation, title: "Read the text before the caret",
              help: "So dictation continues what you were writing (capital letters, spacing, names). Last 300 characters, never saved or logged; never in password fields.",
              kind: .toggle, defaultValue: .bool(true), guardLevel: .offOnly, keywords: "context accessibility caret field"),
        .init(key: "dictation.jevCheck", section: .dictation, title: "Jev meaning check on dictation",
              help: "Sends each cleaned phrase to TypeSafe to confirm the meaning didn't change. Off keeps dictation fully on this Mac.",
              kind: .toggle, defaultValue: .bool(true), guardLevel: .offOnly, keywords: "jev typesafe faithful privacy local"),
        .init(key: "dictation.cloudRefine", section: .dictation, title: "Allow Claude to clean up dictation",
              help: "Only if no on-device model answered. Sends the phrase to Claude (Haiku, tools off). Off by default.",
              kind: .toggle, defaultValue: .bool(false), guardLevel: .offOnly, keywords: "cloud claude haiku polish privacy"),
        .init(key: "writing.assist", section: .dictation, title: "Writing assist",
              help: "Glossary hints and help while you type in work apps.",
              kind: .toggle, defaultValue: .bool(true), guardLevel: .offOnly, keywords: "glossary"),
        .init(key: "muse.enabled", section: .dictation, title: "Muse: ideas while you write",
              help: "Sends your draft to Claude for ideas, after an on-device privacy check.",
              kind: .toggle, defaultValue: .bool(true), guardLevel: .offOnly, keywords: "ideas caret"),
        .init(key: "muse.model", section: .dictation, title: "Muse model",
              help: "Haiku is faster; Sonnet is sharper.",
              kind: .choice { [SettingOption(value: "haiku", label: "Haiku (faster)"),
                               SettingOption(value: "sonnet", label: "Sonnet (sharper)")] },
              defaultValue: .string("haiku"), keywords: "muse ideas"),

        // Meetings
        .init(key: "meetingIntel", section: .meetings, title: "Live meeting intelligence",
              help: "Listens to the call audio for decisions and asks, on-device. Needs Screen Recording.",
              kind: .toggle, defaultValue: .bool(true), guardLevel: .offOnly, keywords: "call intel"),
        .init(key: "autoMeet", section: .meetings, title: "Join Teams meetings muted",
              help: "Offers to join when a meeting starts, always muted, and asks first.",
              kind: .toggle, defaultValue: .bool(true), guardLevel: .offOnly, keywords: "teams join auto"),
        .init(key: "meetily.autorecord", section: .meetings, title: "Auto-record calls in Meetily",
              help: "Bot-free transcripts that feed debriefs.",
              kind: .toggle, defaultValue: .bool(true), guardLevel: .offOnly, keywords: "record transcript meetily"),
        .init(key: "liveCaptions", section: .meetings, title: "Live captions",
              help: "On-device captions of what's said, used for meeting cues. Never stored.",
              kind: .toggle, defaultValue: .bool(true), guardLevel: .offOnly, keywords: "captions subtitles"),

        // Notch & visuals
        .init(key: "notchSensitivity", section: .visuals, title: "Notch sensitivity",
              help: "How quickly the notch opens when the pointer reaches the top of the screen.",
              kind: .choice { WrenHUD.Sensitivity.allCases.map { SettingOption(value: $0.rawValue, label: $0.label) } },
              defaultValue: .string("normal"), keywords: "hover notch"),
        .init(key: "notch.hideInFullscreen", section: .visuals, title: "Hide the notch in full-screen apps",
              help: "The resting notch steps out of the way while a full-screen app is in front. It still opens when Wren talks or listens.",
              kind: .toggle, defaultValue: .bool(false), keywords: "fullscreen full screen hide notch"),
        .init(key: "dropShelf", section: .visuals, title: "Drop shelf",
              help: "Drag a file, link or text onto the notch to Summarise, Keep or draft a Send. Nothing runs until you pick; nothing is sent. Hidden during shares and full screen.",
              kind: .toggle, defaultValue: .bool(true), keywords: "drop drag shelf file link notch park"),
        .init(key: "rightEar", section: .visuals, title: "Right ear",
              help: "What the right side of the open notch shows: smart picks the one thing that matters now (an agent that needs you, a meeting in 10 minutes, a reply you've owed for a day), or off shows nothing. Shares show counts only.",
              kind: .choice { [SettingOption(value: "smart", label: "Smart"), SettingOption(value: "off", label: "Off")] },
              defaultValue: .string("smart"), keywords: "right ear clock time meeting agent waiting"),
        .init(key: "edgeGlow", section: .visuals, title: "Edge glow",
              help: "A thin light on the screen edges while listening, thinking and speaking. Off during shares.",
              kind: .toggle, defaultValue: .bool(true), keywords: "glow light border"),
        .init(key: "glowStyle", section: .visuals, title: "Glow style",
              help: "The colours of the notch's light: Aurora (blue and mint), Ember (warm), or Mono (white).",
              kind: .choice { GlowStyle.allCases.map { SettingOption(value: $0.rawValue, label: $0.label) } },
              defaultValue: .string("aurora"), keywords: "glow colour color palette aurora ember mono warm white"),
        .init(key: "cues.copy", section: .visuals, title: "Light up for copy",
              help: "A short glow on the notch edge when you press ⌘C. The clipboard is never read.",
              kind: .toggle, defaultValue: .bool(false), keywords: "copy clipboard cmd c glow light"),
        .init(key: "cues.screenshot", section: .visuals, title: "Light up for screenshots",
              help: "A short glow on the notch edge when a screenshot is saved.",
              kind: .toggle, defaultValue: .bool(true), keywords: "screenshot capture screen shot glow light"),
        .init(key: "cues.charging", section: .visuals, title: "Light up when charging",
              help: "A short mint glow on the notch edge when the charger is plugged in.",
              kind: .toggle, defaultValue: .bool(true), keywords: "charging charger power battery plug glow light"),
        .init(key: "touchBar.enabled", section: .visuals, title: "Wren on the Touch Bar",
              help: "A Wren key in the Control Strip (its colour shows what Wren is doing). Tap it for hold to talk and one-tap actions for the app in front: summarise this page, draft a reply, rewrite the selection, join the next meeting. Only on Macs with a Touch Bar.",
              kind: .toggle, defaultValue: .bool(true), keywords: "touch bar touchbar control strip keys actions"),
        .init(key: "touchBar.live", section: .visuals, title: "Show what Wren hears and says on the Touch Bar",
              help: "While you talk, dictate or Wren answers, the Touch Bar shows one line of it (and Stop during an answer). It opens for that and closes after. Never while you present.",
              kind: .toggle, defaultValue: .bool(true), keywords: "touch bar transcript dictation answer ticker live"),
        .init(key: "agentWatch.enabled", section: .visuals, title: "Agent Watch",
              help: "Shows your AI coding agents in the notch: amber while one needs you, a green flash when one finishes. Needs the wren-agent hooks.",
              kind: .toggle, defaultValue: .bool(true), keywords: "agents claude code terminal watch"),
        .init(key: "agentWatch.speak", section: .visuals, title: "Say when an agent finishes",
              help: "Wren says \"<project> is done\" out loud. Silent during calls and shares.",
              kind: .toggle, defaultValue: .bool(false), keywords: "agents speak finish voice"),
        .init(key: "agentWatch.ask", section: .visuals, title: "Answer agent permission prompts from the notch",
              help: "When Claude Code asks for permission, Allow or Deny from the notch (⏎ / Esc). Needs the PermissionRequest hook (`wren-agent install-snippet --ask`). Never answers by itself; falls back to Claude Code's own prompt.",
              kind: .toggle, defaultValue: .bool(true), guardLevel: .locked, keywords: "agents approve permission allow deny claude code"),
        .init(key: "agentWatch.askWait", section: .visuals, title: "How long the notch waits for you",
              help: "Seconds before Claude Code's own prompt takes over. Max 45. It answers at once when you're already in that terminal.",
              kind: .number(min: 5, max: 45, step: 5, unit: "s"), defaultValue: .double(20), keywords: "agents approve permission timeout wait"),
        .init(key: "stage.enabled", section: .visuals, title: "Holographic stage",
              help: "Explanations with shape are drawn in a floating panel in step with the answer.",
              kind: .toggle, defaultValue: .bool(true), keywords: "stage hologram panel"),

        // Teleprompter (Teleprompter.swift keeps a live copy; AppDelegate.applySetting syncs it)
        .init(key: "prompter.speed", section: .teleprompter, title: "Scroll speed",
              help: "How fast the script rolls past the reading line.",
              kind: .number(min: 5, max: 120, step: 1, unit: " pt/s"), defaultValue: .double(30), keywords: "prompter scroll faster slower"),
        .init(key: "prompter.followVoice", section: .teleprompter, title: "Pause when I stop talking",
              help: "Rolls only while you speak, so it waits when you pause.",
              kind: .toggle, defaultValue: .bool(false), keywords: "prompter voice follow"),
        .init(key: "prompter.fontSize", section: .teleprompter, title: "Text size",
              help: "Size of the script text.",
              kind: .number(min: 12, max: 40, step: 1, unit: " pt"), defaultValue: .double(20), keywords: "prompter font bigger smaller"),
        .init(key: "prompter.width", section: .teleprompter, title: "Width",
              help: "How wide the teleprompter opens under the notch.",
              kind: .number(min: 320, max: 800, step: 10, unit: " pt"), defaultValue: .double(500), keywords: "prompter wide"),
        .init(key: "prompter.lines", section: .teleprompter, title: "Lines shown",
              help: "How many lines are visible at once.",
              kind: .intChoice((2...10).map { SettingOption(value: String($0), label: "\($0) lines") }),
              defaultValue: .int(4), keywords: "prompter height"),
        .init(key: "prompter.centered", section: .teleprompter, title: "Centre the text",
              help: "Off aligns it to the left.",
              kind: .toggle, defaultValue: .bool(true), keywords: "prompter align center"),
        .init(key: "prompter.ink", section: .teleprompter, title: "Text colour",
              help: "Daylight follows Wren's time-of-day accent.",
              kind: .choice { PrompterInk.allCases.map { SettingOption(value: $0.rawValue, label: $0.label) } },
              defaultValue: .string("white"), keywords: "prompter color ink"),
        .init(key: "prompter.voiceGlow", section: .teleprompter, title: "Voice glow",
              help: "The edge of the teleprompter glows with your voice.",
              kind: .toggle, defaultValue: .bool(true), keywords: "prompter glow"),
        .init(key: "prompter.hideFromShare", section: .teleprompter, title: "Hide from screen shares and recordings",
              help: "You see it; the people on the call don't.",
              kind: .toggle, defaultValue: .bool(true), keywords: "prompter share private"),

        // Intelligence
        .init(key: "work.company", section: .intelligence, title: "Your company or product",
              help: "Optional. Helps meeting notes, the radar and knowledge-base answers talk about your work. Leave it empty to stay generic.",
              kind: .text(placeholder: "Acme"), defaultValue: .string(""), keywords: "work company product team employer"),
        .init(key: "work.about", section: .intelligence, title: "What it does",
              help: "Optional. One line, for example \u{201C}HR and payroll software\u{201D}.",
              kind: .text(placeholder: "HR and payroll software"), defaultValue: .string(""), keywords: "work company sector industry"),
        .init(key: "work.atlassianSite", section: .intelligence, title: "Jira and Confluence site",
              help: "Optional. Lets \u{201C}open ENG-42\u{201D} jump straight to the ticket.",
              kind: .text(placeholder: "yourteam.atlassian.net"), defaultValue: .string(""), guardLevel: .locked,
              keywords: "jira confluence atlassian site tickets"),
        .init(key: "work.jiraProjects", section: .intelligence, title: "Your Jira project keys",
              help: "Optional. Comma-separated, for example ENG, OPS. Wren recognises these keys on screen and in speech.",
              kind: .text(placeholder: "ENG, OPS"), defaultValue: .string(""), keywords: "jira project keys tickets"),
        .init(key: "jev.enabled", section: .intelligence, title: "Fact-check with Jev",
              help: "Optional. A fast judge (the typesafe.ai Jev API, with your own key in ~/.config/typesafe/key) that checks answers, routes turns and guards privacy. Off until you add your own key (wren-jev key, or the welcome window).",
              kind: .toggle, defaultValue: .bool(false), guardLevel: .offOnly, keywords: "jev typesafe judge"),
        .init(key: "jev.model", section: .intelligence, title: "Jev model",
              help: "Pinned Jev model id.",
              kind: .text(placeholder: "jev-1.14.0"), defaultValue: .string("jev-1.14.0"), keywords: "jev"),
        .init(key: "jev.shadowLanes", section: .intelligence, title: "Jev lane hints",
              help: "Jev guesses which lane (web, local, Claude) a question belongs to.",
              kind: .toggle, defaultValue: .bool(true), keywords: "jev lanes router"),
        .init(key: "jev.log", section: .intelligence, title: "Keep a local Jev log",
              help: "~/.wren/jev.log, for calibration. Never leaves the Mac.",
              kind: .toggle, defaultValue: .bool(true), keywords: "jev log"),
        .init(key: "webLane", section: .intelligence, title: "Fast web lane",
              help: "Simple web lookups run without a full Claude turn.",
              kind: .toggle, defaultValue: .bool(true), keywords: "web search fast"),

        // Background agents (read by the CLIs through wren_common.setting; env vars still win)
        .init(key: "keepAwake.agents", section: .agents, title: "Keep awake while an agent is working",
              help: "The Mac won't sleep while a coding agent is working or waiting for you. It lets go 2 minutes after the last one goes idle.",
              kind: .toggle, defaultValue: .bool(false), keywords: "awake sleep caffeine keep mac screen agents working"),
        .init(key: "agents.debriefModel", section: .agents, title: "Meeting debrief model",
              help: "wren-debrief: turns meeting notes into drafts. Env WREN_DEBRIEF_MODEL wins.",
              kind: .choice(claudeModels), defaultValue: .string("sonnet"), keywords: "debrief"),
        .init(key: "agents.agendaModel", section: .agents, title: "Agenda model",
              help: "wren-preflight: today's agenda. Env WREN_AGENDA_MODEL wins.",
              kind: .choice(claudeModels), defaultValue: .string("haiku"), keywords: "preflight agenda"),
        .init(key: "agents.prepModel", section: .agents, title: "Meeting prep model",
              help: "wren-preflight: pre-meeting cards. Env WREN_PREP_MODEL wins.",
              kind: .choice(claudeModels), defaultValue: .string("sonnet"), keywords: "preflight prep"),
        .init(key: "agents.radarModel", section: .agents, title: "Radar model",
              help: "wren-radar: competitors, customers, waiting-on-you. Env WREN_RADAR_MODEL wins.",
              kind: .choice(claudeModels), defaultValue: .string("sonnet"), keywords: "radar"),
        .init(key: "agents.wakeThreshold", section: .agents, title: "Wake-word threshold",
              help: "wren-listen: lower wakes more easily, higher means fewer false wakes. Env WREN_WAKE_THRESHOLD wins.",
              kind: .number(min: 0.2, max: 0.9, step: 0.05, unit: ""), defaultValue: .double(0.5), keywords: "wake sensitivity false"),
    ]

    static func setting(_ key: String) -> WrenSetting? { all.first { $0.key == key } }

    // MARK: Dynamic options

    private static func claudeModels() -> [SettingOption] {
        [SettingOption(value: "haiku", label: "Haiku (fastest)"),
         SettingOption(value: "sonnet", label: "Sonnet"),
         SettingOption(value: "opus", label: "Opus (smartest)")]
    }

    private static func voiceOptions() -> [SettingOption] {
        var out = [SettingOption(value: "", label: "Natural · \(NeuralVoice.voices.first?.label ?? "Wren") (default)")]
        for v in NeuralVoice.voices.dropFirst() { out.append(SettingOption(value: "kokoro:" + v.id, label: "Natural · " + v.label)) }
        let system = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") }
            .sorted { $0.name < $1.name }
        for v in system {
            let q = v.quality == .premium ? " · premium" : v.quality == .enhanced ? " · enhanced" : ""
            out.append(SettingOption(value: v.identifier, label: "System · \(v.name) (\(v.language))\(q)"))
        }
        let cur = Config.voiceId
        if !cur.isEmpty, !out.contains(where: { $0.value == cur }) { out.append(SettingOption(value: cur, label: cur)) }
        return out
    }

    private static func whisperOptions() -> [SettingOption] {
        let dir = Config.modelsDir
        var paths = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
            .filter { $0.hasSuffix(".bin") }.sorted().map { dir + "/" + $0 }
        if !paths.contains(Config.whisperModel) { paths.append(Config.whisperModel) }
        return paths.map { p in
            let name = (p as NSString).lastPathComponent
            return SettingOption(value: p, label: FileManager.default.fileExists(atPath: p) ? name : name + " (missing)")
        }
    }

    // MARK: Read / write

    static func value(_ s: WrenSetting) -> SettingValue {
        guard let raw = d.object(forKey: s.key) else { return s.defaultValue }
        switch s.defaultValue {
        case .bool: return .bool((raw as? Bool) ?? (raw as? NSNumber)?.boolValue ?? false)
        case .int: return .int((raw as? Int) ?? (raw as? NSNumber)?.intValue ?? 0)
        case .double: return .double((raw as? Double) ?? (raw as? NSNumber)?.doubleValue ?? 0)
        case .string: return .string((raw as? String) ?? s.defaultValue.display)
        }
    }

    static func isDefault(_ s: WrenSetting) -> Bool { d.object(forKey: s.key) == nil || value(s) == s.defaultValue }

    static func set(_ s: WrenSetting, _ v: SettingValue) {
        d.set(v.any, forKey: s.key)
        wrenLog("settings: \(s.key) → \(v.display)")
        NotificationCenter.default.post(name: changed, object: s.key)
    }

    static func reset(_ s: WrenSetting) {
        d.removeObject(forKey: s.key)
        wrenLog("settings: \(s.key) reset to \(s.defaultValue.display)")
        NotificationCenter.default.post(name: changed, object: s.key)
    }

    static func resetAll() {
        for s in all { d.removeObject(forKey: s.key) }
        wrenLog("settings: all reset to defaults")
        NotificationCenter.default.post(name: changed, object: nil)
    }

    // MARK: Export / import (a plain JSON of key → value, non-default values only unless `full`)

    static func exportJSON(full: Bool = false) -> Data {
        var out: [String: Any] = [:]
        for s in all where full || !isDefault(s) { out[s.key] = value(s).any }
        return (try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
    }

    /// Applies what it understands; returns keys skipped (unknown or wrong type).
    @discardableResult
    static func importJSON(_ data: Data) -> [String] {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return ["(not a JSON object)"] }
        var skipped: [String] = []
        for (k, raw) in obj {
            guard let s = setting(k), let v = coerce(raw, for: s) else { skipped.append(k); continue }
            d.set(v.any, forKey: k)
        }
        wrenLog("settings: imported \(obj.count - skipped.count) values")
        NotificationCenter.default.post(name: changed, object: nil)
        return skipped
    }

    static func coerce(_ raw: Any, for s: WrenSetting) -> SettingValue? {
        switch s.defaultValue {
        case .bool: return (raw as? Bool).map(SettingValue.bool)
        case .int: return (raw as? Int).map(SettingValue.int)
        case .double: return (raw as? Double).map(SettingValue.double) ?? (raw as? Int).map { .double(Double($0)) }
        case .string: return (raw as? String).map(SettingValue.string)
        }
    }

    // MARK: Schema for wren-config

    /// Written at launch so the CLI validates against exactly what the app understands.
    static func writeSchema() {
        let items: [[String: Any]] = all.map { s in
            var o: [String: Any] = [
                "key": s.key, "section": s.section.slug, "sectionTitle": s.section.rawValue,
                "title": s.title, "help": s.help, "default": s.defaultValue.any, "guard": s.guardLevel.rawValue,
                "keywords": s.keywords,
            ]
            switch s.kind {
            case .toggle: o["type"] = "bool"
            case .choice: o["type"] = "choice"; o["options"] = s.options.map { ["value": $0.value, "label": $0.label] }
            case .intChoice(let opts): o["type"] = "intChoice"; o["options"] = opts.map { ["value": Int($0.value) ?? 0, "label": $0.label] }
            case .number(let lo, let hi, let step, let unit): o["type"] = "number"; o["min"] = lo; o["max"] = hi; o["step"] = step; o["unit"] = unit
            case .text: o["type"] = "text"
            }
            return o
        }
        let doc: [String: Any] = ["domain": Bundle.main.bundleIdentifier ?? "io.github.sir-ad.wren", "version": 1, "settings": items]
        guard let data = try? JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys]) else { return }
        let dir = (schemaPath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        FileManager.default.createFile(atPath: schemaPath, contents: data, attributes: [.posixPermissions: 0o600])
    }

    // MARK: Changes from wren-config

    /// `onChange(key, guarded)`: key is nil when many changed. `guarded` is true when the key isn't `.open`,
    /// so the app can say out loud that something sensitive changed from outside.
    static func observeExternal(onChange: @escaping (String?) -> Void, onOpen: @escaping (String?) -> Void) {
        let dc = DistributedNotificationCenter.default()
        dc.addObserver(forName: Notification.Name(externalChange), object: nil, queue: .main) { n in
            // cfprefsd has the new value; make sure our cached copy is dropped before anyone reads it.
            CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
            let key = n.object as? String
            let k = (key?.isEmpty ?? true) || key == "*" ? nil : key
            wrenLog("settings: changed from wren-config: \(k ?? "several")")
            NotificationCenter.default.post(name: changed, object: k)
            onChange(k)
        }
        dc.addObserver(forName: Notification.Name(openRequest), object: nil, queue: .main) { n in
            onOpen(n.object as? String)
        }
    }
}
