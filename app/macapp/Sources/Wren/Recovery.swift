// Recovery: the two failures you can fix yourself get a next step, not just a sentence (Phase 3 critique, 2026-12-09).
//
//   - Didn't catch that: the hero says so (not "Done · Answered") and tells you how to try again: hold the key and say
//     it again, or type it in the field below.
//   - Claude sign-in expired: the two steps, with Open Terminal and Copy "claude". Wren never runs the command itself:
//     signing in is yours to do.

import AppKit
import SwiftUI

enum Recovery: Equatable {
    case unheard
    case signIn

    /// The failure the island is showing, if it's one of these two.
    static func of(_ phase: NotchPhase, reply: String) -> Recovery? {
        switch phase {
        case .done where Gate.isNonAnswer(reply): return .unheard
        case .attention(let msg) where msg == ModelRouter.signInHelp: return .signIn
        default: return nil
        }
    }

    /// The hero row: title and second line.
    func hero(key: String) -> (title: String, line: String?) {
        switch self {
        case .unheard: return ("Didn't catch that", "Hold \(key) and say it again, or type it below")
        case .signIn: return ("Sign in to Claude", "Wren's sign-in has expired")
        }
    }

    /// The ask field's placeholder under a non-answer.
    static let typeInstead = "Type it instead…"
}

/// The sign-in steps, with the two things Wren can do for you: open Terminal and copy the command.
struct SignInSteps: View {
    var accent: Color
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            step(1, "In Terminal, run", code: "claude")
            step(2, "Then type", code: "/login", after: "and follow the browser")
            HStack(spacing: 8) {
                PillButton(title: "Open Terminal", symbol: "terminal") {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
                        NSWorkspace.shared.openApplication(at: url, configuration: .init())
                    }
                }
                PillButton(title: copied ? "Copied" : "Copy \u{201C}claude\u{201D}", symbol: copied ? "checkmark" : "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("claude", forType: .string)
                    copied = true
                }
                Spacer()
            }
            .padding(.top, 2)
        }
    }

    private func step(_ n: Int, _ text: String, code: String, after: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n)").font(.hud(.footnote, .semibold)).foregroundColor(accent)
                .frame(width: 12, alignment: .trailing)
            Text(text).font(.hud(.body, .regular)).foregroundStyle(HUDInk.primary)
            Text(code).font(.hud(.body, .medium, design: .monospaced)).foregroundStyle(HUDInk.primary)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.white.opacity(0.09)))
            if let after { Text(after).font(.hud(.body, .regular)).foregroundStyle(HUDInk.secondary) }
        }
        .accessibilityElement(children: .combine)
    }
}
