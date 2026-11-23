// Silence — the two ways to make Jarvis stop, both persistent across relaunch.
//
// • Stop listening: the mic is released (no wake word, no follow-ups, no talk-over), for an hour or until you
//   start it again. Typing to Jarvis, push-to-talk and dictation still work. ⌃⌥⌘M (M for mute), or right-click the notch.
// • Kill switch: Jarvis does nothing at all until you turn it back on: no mic, no answers, no dictation, no
//   typed questions, no Muse or writing assist, no proactive hints or briefings; a running turn is cancelled and
//   its Claude session is ended. The menu bar icon turns into a power symbol. ⌃⌃⌥⌘M (M for mute), or right-click the notch.
// Only the menu, the notch right-click and the hotkeys stay alive to turn it back on.

import Foundation

enum Silence {
    private static let d = UserDefaults.standard

    static var killed: Bool {
        get { d.bool(forKey: "killSwitch") }
        set { d.set(newValue, forKey: "killSwitch") }
    }

    static var mutedUntil: Date {
        get { Date(timeIntervalSince1970: d.double(forKey: "listenMutedUntil")) }
        set { d.set(newValue.timeIntervalSince1970, forKey: "listenMutedUntil") }
    }
    static var muted: Bool { Date() < mutedUntil }
    static func mute(for seconds: TimeInterval) { mutedUntil = Date().addingTimeInterval(seconds) }
    static func unmute() { d.set(0.0, forKey: "listenMutedUntil") }
}
