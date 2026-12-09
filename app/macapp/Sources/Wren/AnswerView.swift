// AnswerView: an answer on screen, read like a short note rather than a line of chat.
//
// Replaces ReplyText (Phase 3, step 2). Three things it does that ReplyText didn't:
//   1. Markdown by block: headings, bullet and numbered lists, quotes, code blocks, tables and rules, with inline bold,
//      italics, `code` and links (https only). A plain spoken answer keeps its line breaks, as before.
//   2. The island grows with the answer, up to the answer budget (about 60% of the screen's visible height), then the
//      answer scrolls with a fade at its lower edge. No box with its own small cap inside the island.
//   3. While an answer streams in, each new paragraph or list item fades in (`Motion.content`); the one being written
//      shows plain. Reduce Motion: no fade.
// `AnswerSource` says what the answer is from ("From your calendar", "Thought deeper · from the web"), not how it
// was made. Pure functions here (parsing, labels, budgets) read nothing outside their arguments.

import SwiftUI

// MARK: - Markdown, by block

enum AnswerBlock: Equatable {
    case heading(Int, AttributedString)
    case paragraph(AttributedString)
    case item(marker: String, depth: Int, AttributedString)
    case quote(AttributedString)
    case code(String)
    case table([[AttributedString]])
    case rule

    /// What VoiceOver and the one-line summaries read: the words without the marks.
    var plain: String {
        switch self {
        case .heading(_, let a), .paragraph(let a), .quote(let a): return String(a.characters)
        case .item(let m, _, let a): return (m == "•" ? "" : m + " ") + String(a.characters)
        case .code(let s): return s
        case .table(let rows): return rows.map { $0.map { String($0.characters) }.joined(separator: ", ") }.joined(separator: ". ")
        case .rule: return ""
        }
    }
}

enum AnswerMarkdown {
    /// Splits an answer into blocks, line by line. Forgiving: a fence that hasn't closed yet (the answer is still
    /// streaming) is a code block to the end, and anything it doesn't recognise is a paragraph.
    static func blocks(_ text: String) -> [AnswerBlock] {
        var out: [AnswerBlock] = []
        var para: [String] = []
        var quote: [String] = []
        var table: [String] = []
        var code: [String]? = nil

        func flushPara() {
            if !para.isEmpty { out.append(.paragraph(inline(para.joined(separator: "\n")))); para = [] }
        }
        func flushQuote() {
            if !quote.isEmpty { out.append(.quote(inline(quote.joined(separator: "\n")))); quote = [] }
        }
        func flushTable() {
            guard !table.isEmpty else { return }
            let rows = table.filter { !isTableRule($0) }.map { row in
                cells(row).map { inline($0) }
            }
            if !rows.isEmpty { out.append(.table(rows)) }
            table = []
        }
        func flushAll() { flushPara(); flushQuote(); flushTable() }

        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if var c = code {
                if line.hasPrefix("```") { out.append(.code(c.joined(separator: "\n"))); code = nil } else { c.append(raw); code = c }
                continue
            }
            if line.hasPrefix("```") { flushAll(); code = []; continue }
            if line.isEmpty { flushAll(); continue }
            if line.hasPrefix("|") { flushPara(); flushQuote(); table.append(line); continue } else { flushTable() }
            if let h = heading(line) { flushAll(); out.append(.heading(h.0, inline(h.1))); continue }
            if isRule(line) { flushAll(); out.append(.rule); continue }
            if line.hasPrefix(">") {
                flushPara()
                quote.append(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))
                continue
            } else { flushQuote() }
            if let it = item(raw) { flushPara(); out.append(.item(marker: it.0, depth: it.1, inline(it.2))); continue }
            para.append(line)
        }
        if let c = code { out.append(.code(c.joined(separator: "\n"))) }
        flushAll()
        return out
    }

    /// The answer as plain words on one line (Home's "Last"): no marks, no line breaks. A block that doesn't end a
    /// sentence (a heading, a list item) gets a full stop, so the line still reads as sentences.
    static func plain(_ text: String) -> String {
        blocks(text).map(\.plain).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            .map { b in ".!?:;".contains(b.last!) ? b : b + "." }
            .joined(separator: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    /// Bold, italics, `code`, links and strikethrough, keeping line breaks. Inline code is set in the monospaced
    /// face (Text doesn't do that on its own).
    static func inline(_ s: String) -> AttributedString {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var a = (try? AttributedString(markdown: s, options: opts)) ?? AttributedString(s)
        for run in a.runs where run.inlinePresentationIntent?.contains(.code) == true {
            a[run.range].font = Font.hud(.callout, design: .monospaced)
        }
        return a
    }

    private static func heading(_ line: String) -> (Int, String)? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return (hashes, String(line.dropFirst(hashes + 1)).trimmingCharacters(in: CharacterSet(charactersIn: " #")))
    }

    private static func isRule(_ line: String) -> Bool {
        let s = line.replacingOccurrences(of: " ", with: "")
        guard s.count >= 3, let c = s.first, "-*_".contains(c) else { return false }
        return s.allSatisfy { $0 == c }
    }

    /// A list item: its marker ("•" or "3."), how deep it sits (two spaces or a tab a level) and its text.
    private static func item(_ raw: String) -> (String, Int, String)? {
        let indent = raw.prefix { $0 == " " || $0 == "\t" }
        let depth = min(indent.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2, 3)
        let line = raw.dropFirst(indent.count)
        if let f = line.first, "-*+".contains(f), line.dropFirst().first == " " {
            let rest = String(line.dropFirst(2))
            // A task list's box reads as a mark, not as text.
            if rest.hasPrefix("[ ] ") { return ("○", depth, String(rest.dropFirst(4))) }
            if rest.hasPrefix("[x] ") || rest.hasPrefix("[X] ") { return ("✓", depth, String(rest.dropFirst(4))) }
            return ("•", depth, rest)
        }
        let digits = line.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count <= 3 else { return nil }
        let after = line.dropFirst(digits.count)
        guard let p = after.first, p == "." || p == ")", after.dropFirst().first == " " else { return nil }
        return (digits + ".", depth, String(after.dropFirst(2)))
    }

    private static func isTableRule(_ line: String) -> Bool {
        line.allSatisfy { "|-: ".contains($0) }
    }

    private static func cells(_ line: String) -> [String] {
        var s = Substring(line)
        if s.hasPrefix("|") { s = s.dropFirst() }
        if s.hasSuffix("|") { s = s.dropLast() }
        return s.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

// MARK: - Budget

extension IslandMetrics {
    /// The tallest the island grows for an answer: about 60% of the screen's visible height, never less than the
    /// 320 pt every other state may use, and never past the panel (720 pt, less room for the shadow).
    static func answerBudget(screen visibleHeight: CGFloat) -> CGFloat {
        min(max(visibleHeight * answerShare, expandedMaxSize.height), answerCeiling)
    }
    static let answerShare: CGFloat = 0.6
    static let answerCeiling: CGFloat = 680

    /// What sits around the answer inside the island, measured from the render: the header bar is added separately.
    /// Speaking: the gap, the quiet hero row, the rule and the gaps between them. Done adds the actions and the reply field.
    static let answerChromeSpeaking: CGFloat = 92
    static let answerChromeDone: CGFloat = 180
    /// With widgets below, the answer keeps the old cap and the widgets get the rest.
    static let answerWithWidgets: CGFloat = 168
    /// The answer is never squeezed below this, whatever the screen.
    static let answerMin: CGFloat = 120
    /// The fade at the lower edge of an answer that scrolls, and the room left under its last line.
    static let answerFade: CGFloat = 28

    /// The height the answer itself may take.
    static func answerRoom(screen: CGFloat, bar: CGFloat, done: Bool, widgets: Bool) -> CGFloat {
        if widgets { return answerWithWidgets }
        let chrome = done ? answerChromeDone : answerChromeSpeaking
        return max(answerBudget(screen: screen) - bar - chrome, answerMin)
    }

    /// The answer's column: a short spoken answer keeps the narrow sheet; a long, structured or typed one gets the
    /// full expanded width so it reads at a comfortable measure instead of growing tall.
    static func answerWide(reply: String, typed: Bool) -> Bool {
        if typed || reply.count > answerWideChars { return true }
        return AnswerMarkdown.blocks(reply).contains { b in
            switch b {
            case .paragraph: return false
            default: return true
            }
        }
    }
    static let answerWideChars = 280
}

// MARK: - The view

struct AnswerView: View {
    var text: String
    /// The most height the answer may take before it scrolls (`IslandMetrics.answerRoom`).
    var room: CGFloat
    /// While the answer is still arriving, keep its newest line in view.
    var streaming: Bool = false

    @State private var height: CGFloat = 0

    private var blocks: [AnswerBlock] { AnswerMarkdown.blocks(text.isEmpty ? " " : text) }
    private var overflows: Bool { height > room + 0.5 }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: overflows) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { i, b in
                        AnswerBlockView(block: b)
                            .padding(.top, i == 0 ? 0 : Self.space(before: b, after: blocks[i - 1]))
                            .transition(.opacity)
                    }
                    Color.clear.frame(height: overflows ? IslandMetrics.answerFade : 0).id("end")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .animation(Motion.reduce ? nil : Motion.content, value: blocks.count)
                .background(GeometryReader { g in
                    Color.clear.preference(key: AnswerHeightKey.self, value: g.size.height)
                })
            }
            .onPreferenceChange(AnswerHeightKey.self) { h in
                guard abs(h - height) > 0.5 else { return }
                if height == 0 || Motion.reduce { height = h } else { withAnimation(Motion.content) { height = h } }
            }
            .frame(height: max(min(height, room), 1))
            .mask(fade)
            .onChange(of: text) { _, _ in if streaming { proxy.scrollTo("end", anchor: .bottom) } }
        }
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            url.scheme?.lowercased() == "https" ? .systemAction : .discarded
        })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(blocks.map(\.plain).filter { !$0.isEmpty }.joined(separator: "\n"))
        .accessibilityAddTraits(.isStaticText)
    }

    /// Only an answer that scrolls fades at its lower edge, so you can tell there's more.
    private var fade: some View {
        VStack(spacing: 0) {
            Color.black
            LinearGradient(colors: [.black, .black.opacity(overflows ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                .frame(height: IslandMetrics.answerFade)
        }
    }

    /// Space above a block: more above a heading than below it, list items close together.
    static func space(before b: AnswerBlock, after prev: AnswerBlock) -> CGFloat {
        switch (b, prev) {
        case (.heading, _): return IslandMetrics.pad + 2
        case (.item, .item): return IslandMetrics.gap - 2
        case (_, .heading): return IslandMetrics.gap
        default: return IslandMetrics.answerParagraphGap
        }
    }
}

private struct AnswerHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// One block, in the island's reading voice (`Typo.answer`) and warm ink.
struct AnswerBlockView: View {
    let block: AnswerBlock

    var body: some View {
        switch block {
        case .heading(let level, let a):
            Text(a)
                .font(level <= 2 ? Typo.title : Typo.body.weight(.semibold))
                .foregroundStyle(level <= 2 ? IslandInk.title : IslandInk.body)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let a):
            reading(a)
        case .item(let marker, let depth, let a):
            HStack(alignment: .firstTextBaseline, spacing: IslandMetrics.gap) {
                Text(marker)
                    .font(Typo.answer.monospacedDigit())
                    .foregroundStyle(IslandInk.meta)
                    .frame(minWidth: IslandMetrics.answerMarker, alignment: .leading)
                reading(a)
            }
            .padding(.leading, CGFloat(depth) * IslandMetrics.answerIndent)
        case .quote(let a):
            Text(a)
                .font(Typo.quote(Typo.bodySize + 1))
                .foregroundStyle(HUDInk.secondary)
                .lineSpacing(Typo.answerLineSpacing)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, IslandMetrics.answerIndent)
        case .code(let s):
            Text(s)
                .font(.hud(.body, design: .monospaced))
                .foregroundStyle(IslandInk.body)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(IslandMetrics.rowGap)
                .islandSurface()
        case .table(let rows):
            Grid(alignment: .leading, horizontalSpacing: IslandMetrics.pad, verticalSpacing: IslandMetrics.gap) {
                ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(cell)
                                .font(r == 0 ? Typo.body.weight(.semibold) : Typo.body)
                                .foregroundStyle(r == 0 ? IslandInk.title : IslandInk.body)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if r == 0, rows.count > 1 { HUDRule().gridCellUnsizedAxes(.horizontal) }
                }
            }
        case .rule:
            HUDRule()
        }
    }

    private func reading(_ a: AttributedString) -> some View {
        Text(a)
            .font(Typo.answer)
            .lineSpacing(Typo.answerLineSpacing)
            .foregroundStyle(IslandInk.body)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension IslandMetrics {
    /// A list marker's column, and how far a nested item or a quote steps in.
    static let answerMarker: CGFloat = 14
    static let answerIndent: CGFloat = 16
    /// Between paragraphs: clearly more than the space between lines (`Typo.answerLineSpacing`).
    static let answerParagraphGap: CGFloat = 12
}

// MARK: - What the answer is from

enum AnswerSource {
    /// Where one step of the trace looked, as the end of "From …" (nil for steps that aren't a source).
    static func source(_ step: NotchActivity) -> String? {
        switch step.symbol {
        case "calendar": return "your calendar"
        case "envelope": return "your mail"
        case "bubble.left.and.bubble.right": return "Teams"
        case "checklist": return "Jira"
        case "doc.text": return step.text.contains("Confluence") ? "Confluence" : "your files"
        case "folder", "doc.text.magnifyingglass": return "your files"
        case "globe": return "the web"
        case "eye": return "your screen"
        case "clock.arrow.circlepath": return "your screen history"
        case "person.2.wave.2", "waveform": return "the meeting"
        case "paintpalette": return "Figma"
        case "doc.richtext": return "your artifacts"
        default: return nil
        }
    }

    /// Whether this turn went to the deeper model.
    static func deeper(_ trace: [NotchActivity]) -> Bool {
        trace.contains { $0.text.hasPrefix("Thinking deeper") }
    }

    /// The hero's second line while Wren speaks an answer or after it: what the answer is from.
    /// `fallback` is today's line when the trace names no source ("Speaking", "Answered", "Answered on screen").
    static func subtitle(trace: [NotchActivity], onDevice: Bool, fallback: String) -> String {
        if onDevice { return "Private · on your Mac" }
        var seen: [String] = []
        for s in trace.compactMap(source) where !seen.contains(s) { seen.append(s) }
        let from: String?
        switch seen.count {
        case 0: from = nil
        case 1: from = "from " + seen[0]
        case 2: from = "from \(seen[0]) and \(seen[1])"
        default: from = "from \(seen[0]), \(seen[1]) and \(seen.count - 2) more"
        }
        let parts = [deeper(trace) ? "thought deeper" : nil, from].compactMap { $0 }
        guard let first = parts.first else { return fallback }
        let line = parts.joined(separator: " · ")
        return first.prefix(1).uppercased() + line.dropFirst()
    }
}
