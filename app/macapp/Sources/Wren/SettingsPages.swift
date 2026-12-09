// SettingsPages: about twenty everyday settings in their sections, everything else on one Advanced page
// (Phase 3, step 6; decision: hide, don't delete).
//
// Nothing is removed: every setting keeps its key, its section and its guard, `wren-config` still lists and sets all
// of them, and the Settings search still finds all of them (an advanced hit shows under its section's name). A setting
// is everyday when its key is in `WrenSettings.everyday`; that set is the one place the choice is made.
//
// How the twenty were chosen (2026-12-09): the settings you changed from their defaults (`wren-config`, marked *), the
// ones the first-run and Home flows point at (voice, name, keys, wake word, the kill switch), and one or two per
// section that change what you see every day. Models, thresholds, engines, Jev, Touch Bar details, teleprompter
// typography and the background agents' models are advanced.

import AppKit
import SwiftUI

enum SettingsPage: Hashable {
    case section(SettingSection)
    case advanced

    var title: String {
        switch self { case .section(let s): return s.rawValue; case .advanced: return "Advanced" }
    }
    var symbol: String {
        switch self { case .section(let s): return s.symbol; case .advanced: return "slider.horizontal.3" }
    }
}

extension WrenSetting {
    /// Shown on the Advanced page instead of its section's (search finds it either way).
    var advanced: Bool { !WrenSettings.everyday.contains(key) }
}

extension WrenSettings {
    static let everyday: Set<String> = [
        // General
        "killSwitch", "voiceModel", "projectDir",
        // Voice & Persona
        "voiceId", "persona.address", "persona.name", "persona.length",
        // Listening
        "pttIndex", "wakeWord", "attentionMode", "vernacular",
        // Dictation & Writing
        "dictKey", "polishDictation", "muse.enabled",
        // Meetings
        "meetingIntel", "autoMeet", "liveCaptions",
        // Notch & Visuals
        "notchSensitivity", "edgeGlow", "cues.copy", "agentWatch.speak", "touchBar.enabled",
        // Teleprompter
        "prompter.speed",
        // Intelligence
        "work.jiraProjects",
    ]

    /// The sidebar: each section with at least one everyday setting (Files has its own page), then Advanced.
    static var pages: [SettingsPage] {
        SettingSection.allCases.filter { sec in sec == .files || all.contains { $0.section == sec && !$0.advanced } }
            .map(SettingsPage.section) + [.advanced]
    }

    /// Where `wren-config open <section>` lands: the section, or Advanced when all of it is advanced.
    static func page(for s: SettingSection) -> SettingsPage {
        pages.contains(.section(s)) ? .section(s) : .advanced
    }
}

/// `Wren --settings-only --png <file> [--page <slug|advanced>] [--query <words>]`: the Settings window, read back to a
/// PNG, then quit. The window's own pixels only.
enum SettingsSnapshot {
    static func after(window: NSWindow, model: SettingsModel) {
        let a = CommandLine.arguments
        guard a.contains("--settings-only"), let i = a.firstIndex(of: "--png"), i + 1 < a.count else { return }
        if let p = a.firstIndex(of: "--page"), p + 1 < a.count {
            let slug = a[p + 1]
            model.page = slug == "advanced" ? .advanced
                : SettingSection.allCases.first { $0.slug == slug }.map(WrenSettings.page(for:)) ?? .section(.general)
        }
        if let q = a.firstIndex(of: "--query"), q + 1 < a.count { model.query = a[q + 1] }
        // A split view doesn't draw into a cached bitmap, so the system captures this one window by its number
        // (`screencapture -l`: that window's pixels only, nothing else on screen).
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-o", "-l", String(window.windowNumber), a[i + 1]]
            let ok = (try? p.run()) != nil
            p.waitUntilExit()
            exit(ok && p.terminationStatus == 0 ? 0 : 1)
        }
    }
}
