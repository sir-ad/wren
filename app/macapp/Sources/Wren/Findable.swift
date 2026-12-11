// Findable: what Wren can do, in one table (Phase 3, step 5).
//
// The voice commands were invisible: FastActions and QuickAnswer are regular expressions, so nothing in the UI said
// "Volume 30" or "Timer 10 minutes" works, instantly, with no model. `WrenCommands.all` is that list, with a phrase for
// each that the strict patterns really match (`Wren --findable-check` proves it). Three surfaces read it:
//   - "/" in the ask field lists the questions for the app you were in (ContextActions) and every command, filtered as
//     you type; ↑↓ move, Return picks, Esc closes. A command fills the field with its phrase (edit it, Return runs it);
//     a question for the app runs at once, like its chip.
//   - "What can you do?" is answered from the table and the app's questions, on the Mac (no Claude turn).
//   - An empty Home says "/ every command" where the quote was; the quote stays for the evening.
// Nothing here sends, posts or approves: a pick fills the field or asks Wren, the same as typing it.

import SwiftUI

struct WrenCommand: Identifiable, Equatable {
    enum Kind: Equatable {
        case mac      // FastActions: runs on your Mac at once
        case quick    // QuickAnswer: answered on your Mac at once
        case wren     // Wren's own commands (the room, Muse, the approval word)
        case ask      // a question for Claude
    }
    let title: String
    let say: String
    let symbol: String
    let kind: Kind
    var id: String { say }

    /// Shown at the end of a row: where it runs.
    var place: String {
        switch kind {
        case .mac, .quick: return "On your Mac"
        case .wren: return "Wren"
        case .ask: return "Asks Wren"
        }
    }
}

enum WrenCommands {
    static let all: [WrenCommand] = [
        // Your Mac (FastActions)
        .init(title: "Open an app", say: "Open Safari", symbol: "arrow.up.forward.app", kind: .mac),
        .init(title: "Volume", say: "Volume 30", symbol: "speaker.wave.2", kind: .mac),
        .init(title: "Mute", say: "Mute", symbol: "speaker.slash", kind: .mac),
        .init(title: "Dark mode", say: "Dark mode on", symbol: "circle.lefthalf.filled", kind: .mac),
        .init(title: "Timer", say: "Timer 10 minutes", symbol: "timer", kind: .mac),
        .init(title: "Reminder", say: "Remind me to call Tara at 4 pm", symbol: "bell", kind: .mac),
        .init(title: "Note", say: "Take a note: book the venue", symbol: "note.text", kind: .mac),
        .init(title: "Search the web", say: "Google payroll compliance 2026", symbol: "magnifyingglass", kind: .mac),
        .init(title: "Music", say: "Play music", symbol: "play", kind: .mac),
        .init(title: "Next song", say: "Next song", symbol: "forward", kind: .mac),
        .init(title: "Screenshot", say: "Take a screenshot", symbol: "camera.viewfinder", kind: .mac),
        .init(title: "Lock the screen", say: "Lock my screen", symbol: "lock", kind: .mac),
        .init(title: "Keep awake", say: "Turn on caffeine for 2 hours", symbol: "cup.and.saucer", kind: .mac),
        .init(title: "Wi-Fi", say: "Wi-Fi off", symbol: "wifi", kind: .mac),
        .init(title: "Full screen", say: "Full screen", symbol: "arrow.up.left.and.arrow.down.right", kind: .mac),
        .init(title: "Run a shortcut", say: "Run shortcut Morning", symbol: "square.stack.3d.up", kind: .mac),
        .init(title: "Remember a fact", say: "Remember that Tara is off on Friday", symbol: "bookmark", kind: .mac),
        // Instant answers (QuickAnswer)
        .init(title: "Time", say: "What time is it", symbol: "clock", kind: .quick),
        .init(title: "Maths", say: "18% of 2400", symbol: "plus.forwardslash.minus", kind: .quick),
        .init(title: "Battery", say: "How much battery left", symbol: "battery.75percent", kind: .quick),
        // Wren
        .init(title: "What can you do?", say: "What can you do?", symbol: "questionmark.circle", kind: .wren),
        .init(title: "Ideas for your draft", say: "Give me ideas", symbol: "lightbulb", kind: .wren),
        .init(title: "Open the room", say: "Open your room", symbol: "square.grid.2x2", kind: .wren),
        .init(title: "Approve a step Wren stopped at", say: "Go ahead", symbol: "checkmark.circle", kind: .wren),
        // Questions
        .init(title: "Your day", say: "What's next today?", symbol: "calendar", kind: .ask),
        .init(title: "Waiting on you", say: "What's waiting on me?", symbol: "tray.full", kind: .ask),
        .init(title: "Before a meeting", say: "Prep me for my next meeting", symbol: "person.2", kind: .ask),
    ]

    /// `Wren --findable-check`: every `.mac` phrase must match FastActions and every `.quick` one QuickAnswer, exactly
    /// as typed. Prints each and exits 1 on a miss.
    static func check() -> Bool {
        var ok = true
        for c in all where c.kind == .mac || c.kind == .quick {
            let hit = c.kind == .mac ? FastActions.parse(c.say)?.args.joined(separator: " ") : QuickAnswer.answer(c.say)
            print(hit == nil ? "MISS" : "ok  ", c.say, "→", hit ?? "nil")
            if hit == nil { ok = false }
        }
        return ok
    }

    /// "What can you do?": a short line to say and the full list for the screen (markdown, read by AnswerView).
    static func help(app: String?, actions: [ContextAction]) -> (spoken: String, screen: String) {
        let here = ContextChips.chips(actions).compactMap { a -> String? in
            if case .ask = a.kind { return "**\(a.title)**" } else { return nil }
        }
        func line(_ k: WrenCommand.Kind, _ n: Int) -> String {
            all.filter { $0.kind == k }.prefix(n).map { "\"\($0.say)\"" }.joined(separator: " · ")
        }
        var md = "Say it, or type it in the field. Type **/** there for the whole list.\n\n"
        if !here.isEmpty {
            md += "## \(app.map { "In \($0)" } ?? "Here")\n\n" + here.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
        }
        md += """
            ## Your Mac, instantly
            - \(line(.mac, 4))
            - \(all.filter { $0.kind == .mac }.dropFirst(4).prefix(4).map { "\"\($0.say)\"" }.joined(separator: " · "))
            - \(line(.quick, 3))

            ## Your work
            - \(line(.ask, 3)): your calendar, mail, Jira and the web
            - Talk over me any time · "Give me ideas" while you write · "Go ahead" approves a step I stopped at
            """
        let spoken = here.isEmpty
            ? "Ask me about your day, or have me do things on your Mac. The list is on screen."
            : "Here in \(app ?? "this app") I can \(here.prefix(2).map { $0.replacingOccurrences(of: "**", with: "").lowercased() }.joined(separator: " or ")). The rest is on screen."
        return (spoken, md)
    }
}

// MARK: - "/" in the ask field

enum SlashItem: Identifiable, Equatable {
    case here(ContextAction)
    case command(WrenCommand)

    var id: String {
        switch self { case .here(let a): return "here-" + a.id; case .command(let c): return "cmd-" + c.id }
    }
}

/// The row picked with ↑↓ (shared by the field and the list, reset as the text changes).
final class SlashPick: ObservableObject {
    static let shared = SlashPick()
    @Published var index = 0
}

enum Slash {
    /// nil unless the field starts with "/". Questions for the app first, then the commands; filtered by the rest.
    static func items(_ text: String, actions: [ContextAction]) -> [SlashItem]? {
        guard text.hasPrefix("/") else { return nil }
        let q = text.dropFirst().trimmingCharacters(in: .whitespaces).lowercased()
        func hit(_ s: String...) -> Bool { q.isEmpty || s.contains { $0.lowercased().contains(q) } }
        let here = ContextChips.chips(actions).filter { a in
            if case .ask = a.kind { return hit(a.title) } else { return false }
        }
        return here.map(SlashItem.here) + WrenCommands.all.filter { hit($0.title, $0.say) }.map(SlashItem.command)
    }

    /// Return in the field: picks the highlighted row. false when the field isn't a "/" list (or nothing matches), so
    /// the field sends its text as usual.
    static func take(_ model: NotchModel) -> Bool {
        guard let items = items(model.askText, actions: model.contextActions), !items.isEmpty else { return false }
        pick(items[min(SlashPick.shared.index, items.count - 1)], model)
        return true
    }

    static func pick(_ item: SlashItem, _ model: NotchModel) {
        SlashPick.shared.index = 0
        switch item {
        case .here(let a):
            model.askText = ""
            model.onContextAction(a)
        case .command(let c):
            model.askText = c.say        // edit it, or Return to run it
        }
    }

    static func move(_ by: Int, _ model: NotchModel) -> Bool {
        guard let items = items(model.askText, actions: model.contextActions), !items.isEmpty else { return false }
        SlashPick.shared.index = max(0, min(items.count - 1, SlashPick.shared.index + by))
        return true
    }
}

extension View {
    /// The "/" list under an ask field, and its keys (↑↓ move, Esc closes; Return is the field's own `Slash.take`).
    func slashCommands(_ model: NotchModel) -> some View { modifier(SlashCommands(model: model)) }
}

private struct SlashCommands: ViewModifier {
    @ObservedObject var model: NotchModel
    @ObservedObject private var pick = SlashPick.shared

    func body(content: Content) -> some View {
        let items = Slash.items(model.askText, actions: model.contextActions)
        VStack(alignment: .leading, spacing: IslandMetrics.gap) {
            content
                .onKeyPress(.downArrow) { Slash.move(1, model) ? .handled : .ignored }
                .onKeyPress(.upArrow) { Slash.move(-1, model) ? .handled : .ignored }
                .onKeyPress(.escape) {
                    guard items != nil else { return .ignored }
                    model.askText = ""
                    return .handled
                }
            if let items {
                SlashList(items: items, index: pick.index) { Slash.pick($0, model) }
                    .transition(.islandIn)
            }
        }
        .onChange(of: model.askText) { _, _ in pick.index = 0 }
        .animation(Motion.state, value: items == nil)
    }
}

struct SlashList: View {
    let items: [SlashItem]
    let index: Int
    let onPick: (SlashItem) -> Void

    var body: some View {
        if items.isEmpty {
            Text("No command matches. Return asks Wren.")
                .font(Typo.meta).foregroundStyle(IslandInk.meta)
                .padding(.horizontal, IslandMetrics.rowInset)
                .frame(minHeight: IslandMetrics.slashRow, alignment: .leading)
        } else {
            // A window of rows around the highlighted one, so ↑↓ reach the whole list without a scroll view.
            let shown = IslandMetrics.slashRows
            let start = max(0, min(index - shown / 2, items.count - shown))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(items.enumerated()).dropFirst(start).prefix(shown), id: \.element.id) { i, item in
                    SlashRow(item: item, lit: i == index) { onPick(item) }
                }
                if items.count > shown {
                    Text("\(index + 1) of \(items.count) · ↑↓ to see more")
                        .font(Typo.micro).foregroundStyle(IslandInk.micro)
                        .padding(.horizontal, IslandMetrics.rowInset)
                        .padding(.top, IslandMetrics.slashFooterGap)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Commands")
        }
    }
}

private struct SlashRow: View {
    let item: SlashItem
    let lit: Bool
    let onTap: () -> Void
    @State private var hover = false

    var body: some View {
        let (symbol, title, detail, place): (String, String, String, String) = {
            switch item {
            case .here(let a): return (a.symbol, a.title, "", "Asks Wren")
            case .command(let c): return (c.symbol, c.title, c.say, c.place)
            }
        }()
        Button(action: onTap) {
            HStack(spacing: IslandMetrics.gap) {
                Image(systemName: symbol).font(Typo.meta).foregroundStyle(IslandInk.meta)
                    .frame(width: IslandMetrics.glyph + IslandMetrics.gap)
                Text(title).font(Typo.body).foregroundStyle(IslandInk.body).lineLimit(1)
                if !detail.isEmpty {
                    Text("\u{201C}\(detail)\u{201D}").font(Typo.meta).foregroundStyle(IslandInk.meta).lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: IslandMetrics.gap)
                Text(place).font(Typo.micro).foregroundStyle(IslandInk.micro).fixedSize()
            }
            .padding(.horizontal, IslandMetrics.rowInset)
            .frame(maxWidth: .infinity, minHeight: IslandMetrics.slashRow, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: IslandMetrics.rowRadius, style: .continuous)
                .fill(lit || hover ? IslandMetrics.fill2 : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.hover) { hover = h } }
        .accessibilityLabel(detail.isEmpty ? title : "\(title): \(detail)")
        .accessibilityHint(item.isHere ? "Asks Wren now" : "Puts it in the field")
        .accessibilityAddTraits(lit ? .isSelected : [])
    }
}

private extension SlashItem {
    var isHere: Bool { if case .here = self { return true } else { return false } }
}

// MARK: - Empty Home

/// In the keycap row beside "Ask Wren" and "Dictate anywhere": type "/" in the field for every command.
struct FindKey: View {
    var body: some View {
        HStack(spacing: IslandMetrics.keyGap) {
            Keycap(text: "/")
            Text("Every command").font(Typo.body).foregroundStyle(IslandInk.meta)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Type slash in the field for every command, and what works in this app")
    }
}

/// Where the quote was. By day the "/" key in the row above is the way in, so the line stays empty; the quote keeps
/// the evening (dusk and night).
struct FindHint: View {
    var phase: DayPhase

    var body: some View {
        if phase == .dusk || phase == .night {
            QuoteView(quote: Quotes.ofTheDay(), size: Typo.bodySize, dim: true)
        }
    }
}

extension IslandMetrics {
    /// The "/" list: rows shown at once, a row's height (a 24 pt hit area and more), the gap before its footer.
    static let slashRows = 5
    static let slashRow: CGFloat = 26
    static let slashFooterGap: CGFloat = 4
    /// A keycap and its label.
    static let keyGap: CGFloat = 7
}
