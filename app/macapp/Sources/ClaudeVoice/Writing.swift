// WritingAssist — quiet context while you write. It never rewrites anything unprompted.
//
// Detecting writing uses keystroke TIMING only: a global key-down monitor counts presses (no
// characters are read) and Jarvis checks the focused element's role. Writing = 25+ keys in 20 s
// in a text area or a large text field. Password fields, secure input and password managers are
// skipped, and so are calls, shares and dictation.
//
// When you pause for 4 s, Jarvis reads the field's text once, locally (never stored, logged or
// sent anywhere), and shows a small pill beside the field only when it finds something concrete:
//   • what team acronyms in the draft mean (from ~/.jarvis/knowledge/glossary.md)
//   • who you're writing to (Teams/Slack chat title): role and what they own, from team.md, plus
//     drafts of yours that mention them. Work facts only, each with its source.
//   • a longer message with no clear ask, or an ask with no deadline.
// Click a line to ask Jarvis about it; the pill leaves after 10 s unless you hover it.

import AppKit
import Carbon
import SwiftUI

struct PillLine: Identifiable, Equatable {
    let id = UUID()
    var symbol: String
    var text: String
    var source: String?
    var ask: String?
    var term: String? = nil
}

/// Cut at a word boundary, with an ellipsis.
func trimWords(_ s: String, _ max: Int) -> String {
    guard s.count > max else { return s }
    var cut = String(s.prefix(max))
    if let sp = cut.lastIndex(of: " ") { cut = String(cut[..<sp]) }
    return cut.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:.(")) + "…"
}

final class WritingAssist {
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "writing.assist") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "writing.assist") }
    }

    /// Calls, shares, dictation: stay out of the way.
    var allowed: () -> Bool = { true }
    /// True while a writing burst is going on (other ambient surfaces hold back).
    private(set) var writing = false

    private var monitor: Any?
    private var stamps: [Date] = []
    private var pauseWork: DispatchWorkItem?
    private var lastPill = Date.distantPast
    private var shownFor: [String: Date] = [:]
    private var panel: CardPanel?
    private var fadeWork: DispatchWorkItem?
    private let model = PillModel()

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            // Timing only. Shortcuts (⌘/⌃) don't count as writing.
            guard !ev.modifierFlags.contains(.command), !ev.modifierFlags.contains(.control) else { return }
            self?.key()
        }
    }

    private func key() {
        guard Self.enabled else { return }
        let now = Date()
        stamps.append(now)
        stamps.removeAll { now.timeIntervalSince($0) > 20 }
        if stamps.count >= 12, !writing {
            writing = true
            // A writing burst has started: get Muse's model ready (and the browser's text readable) now.
            if let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier,
               bundle != Bundle.main.bundleIdentifier, allowed() {
                let pid = app.processIdentifier
                DispatchQueue.global(qos: .utility).async {
                    Self.enableWebAccessibility(pid: pid, bundle: bundle)
                    let title = ContextReader.windowTitles(pid: pid).first ?? ""
                    DispatchQueue.main.async { Muse.shared.writingStarted(bundle: bundle, title: title) }
                }
            }
        }
        if panel?.isVisible == true { hidePill() }        // typing again: get out of the way
        Muse.shared.typingResumed()
        followCaret()
        pauseWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.paused() }
        pauseWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: w)
    }

    private func paused() {
        let wasWriting = writing
        writing = false
        stamps.removeAll()
        guard wasWriting, Self.enabled else { return }
        guard allowed() else { return note("call, share or dictation") }
        guard !IsSecureEventInputEnabled() else { return note("secure input (password field)") }
        guard let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier,
              !ContextReader.sensitive.contains(where: { bundle.hasPrefix($0) }),
              bundle != Bundle.main.bundleIdentifier else { return }
        let pid = app.processIdentifier
        DispatchQueue.global(qos: .utility).async {
            guard let field = Self.focusedField(pid: pid) else {
                DispatchQueue.main.async { self.note("couldn't read the text field in \(bundle)") }; return
            }
            let title = ContextReader.windowTitles(pid: pid).first ?? ""
            DispatchQueue.main.async { Muse.shared.paused(text: field.text, bundle: bundle, title: title, field: field.frame, caret: field.caret) }
            guard Date().timeIntervalSince(self.lastPill) > 8 * 60 else { return }   // the pill stays rare
            let lines = Self.compose(text: field.text, windowTitle: title, appName: app.localizedName ?? "")
            DispatchQueue.main.async {
                guard !lines.isEmpty, self.allowed() else { return }
                let key = bundle + "|" + title
                guard Date().timeIntervalSince(self.shownFor[key] ?? .distantPast) > 30 * 60 else { return }
                self.shownFor[key] = Date()
                self.lastPill = Date()
                AmbientBudget.spend()
                jarvisLog("writing: pill with \(lines.count) line(s)")
                lines.compactMap(\.term).forEach(Glossary.markShown)
                self.showPill(lines, near: field.frame)
            }
        }
    }

    private var lastNote: [String: Date] = [:]
    private func note(_ why: String) {
        guard Date().timeIntervalSince(lastNote[why] ?? .distantPast) > 60 else { return }
        lastNote[why] = Date()
        jarvisLog("writing: pause skipped (\(why))")
    }

    // MARK: The caret, for Muse's mark (position only: the text isn't read)

    private var caretBusy = false, caretAgain = false
    private static var titles: [pid_t: (String, Date)] = [:]

    /// At most one caret read in flight, and one more after it with the latest position, so the mark keeps
    /// up with fast typing without an Accessibility call per key.
    private func followCaret() {
        guard Muse.enabled, Muse.shared.wantsCaret else { return }
        if caretBusy { caretAgain = true; return }
        guard let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier,
              bundle != Bundle.main.bundleIdentifier, !ContextReader.sensitive.contains(where: { bundle.hasPrefix($0) }) else { return }
        caretBusy = true
        let pid = app.processIdentifier, writing = self.writing
        DispatchQueue.global(qos: .userInitiated).async {
            var title = ""
            if let (t, at) = Self.titles[pid], Date().timeIntervalSince(at) < 3 { title = t }
            else { title = ContextReader.windowTitles(pid: pid).first ?? ""; Self.titles[pid] = (title, Date()) }
            let geo = Muse.isLongForm(bundle: bundle, title: title) ? Self.caretGeometry(pid: pid) : nil
            DispatchQueue.main.async {
                if let geo { Muse.shared.caret(geo.caret, field: geo.field, bundle: bundle, app: app, writing: writing) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    self.caretBusy = false
                    if self.caretAgain { self.caretAgain = false; self.followCaret() }
                }
            }
        }
    }

    /// The focused text element's frame and caret rect (nil for password fields).
    static func caretGeometry(pid: pid_t) -> (caret: CGRect?, field: CGRect)? {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.2)
        guard let el: AXUIElement = ContextReader.copy(axApp, kAXFocusedUIElementAttribute) else { return nil }
        let role: String = ContextReader.copy(el, kAXRoleAttribute) ?? ""
        let subrole: String = ContextReader.copy(el, kAXSubroleAttribute) ?? ""
        guard subrole != (kAXSecureTextFieldSubrole as String), role != "AXSecureTextField" else { return nil }
        return (caretRect(el), frame(el))
    }

    static func frame(_ el: AXUIElement) -> CGRect {
        guard let pv: AXValue = ContextReader.copy(el, kAXPositionAttribute),
              let sv: AXValue = ContextReader.copy(el, kAXSizeAttribute) else { return .zero }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pv, .cgPoint, &p); AXValueGetValue(sv, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }

    /// Where the insertion point is, on screen (AX coordinates): the bounds of the empty range at the end of
    /// the selection, or else the character just before it.
    static func caretRect(_ el: AXUIElement) -> CGRect? {
        guard let rv: AXValue = ContextReader.copy(el, kAXSelectedTextRangeAttribute) else { return nil }
        var sel = CFRange()
        guard AXValueGetValue(rv, .cfRange, &sel) else { return nil }
        func bounds(_ loc: Int, _ len: Int) -> CGRect? {
            var r = CFRange(location: loc, length: len)
            guard let arg = AXValueCreate(.cfRange, &r) else { return nil }
            var out: CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(el, kAXBoundsForRangeParameterizedAttribute as CFString, arg, &out) == .success,
                  let v = out, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
            var rect = CGRect.zero
            guard AXValueGetValue(v as! AXValue, .cgRect, &rect), rect.height > 1, rect.height < 200, rect.origin != .zero else { return nil }
            return rect
        }
        // TextEdit reports the empty range at the end of the text one line too high, so the character before
        // the caret wins when the two agree on x; the empty range only when the caret is on a fresh line.
        let end = sel.location + sel.length
        let zero = bounds(end, 0), prev = end > 0 ? bounds(end - 1, 1) : nil
        if let p = prev, zero.map({ abs($0.minX - p.maxX) < 4 }) ?? true { return CGRect(x: p.maxX, y: p.minY, width: 1, height: p.height) }
        if let z = zero { return CGRect(x: z.minX, y: z.minY, width: 1, height: z.height) }
        return nil
    }

    // MARK: Focused field (role check + one read of its text)

    struct Field { var text: String; var frame: CGRect; var caret: CGRect? = nil }

    private static var webEnabled = Set<pid_t>()
    private static let webLock = NSLock()
    private static let webApps = ["com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser",
                                  "ai.perplexity.comet", "notion.id", "md.obsidian", "com.tinyspeck.slackmacgap"]
    /// Chrome and Electron apps only build their accessibility tree for assistive apps that ask for it, so
    /// a LinkedIn or Notion editor has no readable text until this is set (once per app launch).
    static func enableWebAccessibility(pid: pid_t, bundle: String) {
        guard webApps.contains(where: { bundle.hasPrefix($0) }) else { return }
        webLock.lock(); let fresh = webEnabled.insert(pid).inserted; webLock.unlock()
        guard fresh else { return }
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    static func focusedField(pid: pid_t, minChars: Int = 40) -> Field? {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.25)
        guard let el: AXUIElement = ContextReader.copy(axApp, kAXFocusedUIElementAttribute) else { return nil }
        let role: String = ContextReader.copy(el, kAXRoleAttribute) ?? ""
        let subrole: String = ContextReader.copy(el, kAXSubroleAttribute) ?? ""
        guard subrole != (kAXSecureTextFieldSubrole as String), role != "AXSecureTextField" else { return nil }
        var frame = CGRect.zero
        if let pv: AXValue = ContextReader.copy(el, kAXPositionAttribute),
           let sv: AXValue = ContextReader.copy(el, kAXSizeAttribute) {
            var p = CGPoint.zero, s = CGSize.zero
            AXValueGetValue(pv, .cgPoint, &p); AXValueGetValue(sv, .cgSize, &s)
            frame = CGRect(origin: p, size: s)
        }
        var isArea = role == "AXTextArea" || (role == "AXTextField" && (frame.height > 40 || frame.width > 360))
        // Web editors (contenteditable: LinkedIn, Docs, Notion) often report a group or web area; an editable
        // value that's big enough counts.
        if !isArea, frame.height > 60, role != "AXSecureTextField" {
            var settable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue { isArea = true }
        }
        guard isArea, let text: String = ContextReader.copy(el, kAXValueAttribute) else { return nil }
        // Long documents: the end is where you're writing.
        let t = text.count > 4000 ? String(text.suffix(4000)) : text
        guard t.count >= minChars else { return nil }
        return Field(text: t, frame: frame, caret: caretRect(el))
    }

    // MARK: What to say (local, rule-based, concrete only)

    static func compose(text: String, windowTitle: String, appName: String) -> [PillLine] {
        var out: [PillLine] = []
        // 1. Who you're writing to.
        if let name = recipient(windowTitle: windowTitle, appName: appName), let s = Stakeholders.lookup(name) {
            out.append(PillLine(symbol: "person.crop.circle", text: s.summary, source: s.source,
                                ask: "I'm writing to \(s.name). What is \(s.name) waiting on from me right now? "
                                    + "Check recent Jira, mail and Teams; work items only, with sources."))
            if s.drafts > 0 {
                out.append(PillLine(symbol: "tray.full", text: "\(s.drafts) draft\(s.drafts == 1 ? "" : "s") of yours mention \(s.first)",
                                    source: "Jarvis drafts", ask: "Show my pending drafts that mention \(s.name)."))
            }
        }
        // 2. Ask and deadline.
        let lower = text.lowercased()
        let words = text.split(whereSeparator: \.isWhitespace).count
        let hasAsk = text.contains("?") || lower.range(of: #"\b(can you|could you|would you|please|let me know|need you|kindly|request)\b"#,
                                                       options: .regularExpression) != nil
        let hasWhen = lower.range(of: #"\b(today|tonight|tomorrow|eod|eow|by (mon|tue|wed|thu|fri|sat|sun|end|next|the)|this week|next week|monday|tuesday|wednesday|thursday|friday|\d{1,2}(st|nd|rd|th)?\s?(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)|\d{1,2}[:.]\d{2}|asap)\b"#,
                                     options: .regularExpression) != nil
        if words >= 60 && !hasAsk {
            out.append(PillLine(symbol: "questionmark.bubble", text: "No clear ask yet. What do you need from them?", source: nil))
        } else if hasAsk && !hasWhen && words >= 18 {
            out.append(PillLine(symbol: "calendar.badge.clock", text: "There's an ask, but no date. Add when you need it?", source: nil))
        }
        // 3. Team acronyms in the draft, each explained at most twice (you know them after that).
        for (term, meaning) in Glossary.matches(in: text) where Glossary.isFresh(term) && out.count < 3 {
            out.append(PillLine(symbol: "character.book.closed", text: "\(term): \(trimWords(meaning, 100))", source: "glossary", term: term))
        }
        return Array(out.prefix(3))
    }

    /// Teams: "Chat | Name | Microsoft Teams"; Slack: "Name (DM) - Workspace - Slack".
    static func recipient(windowTitle t: String, appName: String) -> String? {
        let parts = t.components(separatedBy: " | ").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count >= 2, parts[0].lowercased() == "chat" { return parts[1] }
        if appName.lowercased().contains("slack"), let r = t.range(of: " (DM)") { return String(t[..<r.lowerBound]) }
        return nil
    }

    // MARK: Pill

    private func showPill(_ lines: [PillLine], near axFrame: CGRect) {
        model.lines = lines
        model.hovering = false
        if panel == nil {
            let host = FirstClickHostingView(rootView: PillView(model: model, onClose: { [weak self] in self?.hidePill() }))
            let p = CardPanel(contentRect: NSRect(x: 0, y: 0, width: 330, height: 120),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
            p.level = .floating
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
            p.sharingType = .none
            p.contentView = host
            panel = p
        }
        guard let p = panel, let host = p.contentView as? FirstClickHostingView<PillView> else { return }
        let size = host.fittingSize
        // AX frames are top-left based on the primary screen; flip to AppKit coordinates.
        let primaryH = NSScreen.screens.first?.frame.height ?? 900
        var origin = CGPoint(x: axFrame.maxX - size.width, y: primaryH - axFrame.maxY - size.height - 8)
        if axFrame == .zero, let s = NSScreen.main { origin = CGPoint(x: s.visibleFrame.maxX - size.width - 16, y: s.visibleFrame.minY + 24) }
        if let s = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: axFrame.midX, y: primaryH - axFrame.midY)) }) ?? NSScreen.main {
            origin.x = min(max(origin.x, s.visibleFrame.minX + 8), s.visibleFrame.maxX - size.width - 8)
            origin.y = min(max(origin.y, s.visibleFrame.minY + 8), s.visibleFrame.maxY - size.height - 8)
        }
        p.setFrame(NSRect(origin: origin, size: size), display: true)
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Motion.reduce ? 0.1 : 0.25
            p.animator().alphaValue = 1
        }
        scheduleFade()
    }

    private func scheduleFade() {
        fadeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.model.hovering { self.scheduleFade(); return }
            self.hidePill()
        }
        fadeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: w)
    }

    func hidePill() {
        fadeWork?.cancel()
        guard let p = panel, p.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            p.animator().alphaValue = 0
        }, completionHandler: { p.orderOut(nil) })
    }
}

final class PillModel: ObservableObject {
    @Published var lines: [PillLine] = []
    @Published var hovering = false
}

struct PillView: View {
    @ObservedObject var model: PillModel
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(model.lines) { l in
                if let a = l.ask {
                    Button { WidgetHub.send(a); onClose() } label: { row(l) }.buttonStyle(.plain)
                } else {
                    row(l)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(width: 330, alignment: .leading)
        .background(ZStack { Glass(); Color.black.opacity(0.5) })
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 0.6))
        .onHover { model.hovering = $0 }
        .environment(\.colorScheme, .dark)
    }

    private func row(_ l: PillLine) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: l.symbol).font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(Color(red: 0.42, green: 0.84, blue: 1.0)).frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(l.text).font(.system(size: 12)).foregroundColor(.white.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
                if let s = l.source {
                    Text(s).font(.system(size: 9.5, weight: .medium)).foregroundColor(.white.opacity(0.42))
                }
            }
            Spacer(minLength: 0)
            if l.ask != nil {
                Image(systemName: "arrow.up.right").font(.system(size: 8.5, weight: .bold)).foregroundColor(.white.opacity(0.35))
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Glossary (team acronyms)

enum Glossary {
    private static var cache: [String: String]?
    private static var loadedAt = Date.distantPast

    static func terms() -> [String: String] {
        if let c = cache, Date().timeIntervalSince(loadedAt) < 3600 { return c }
        var out: [String: String] = [:]
        let path = NSString(string: "~/.jarvis/knowledge/glossary.md").expandingTildeInPath
        for line in (try? String(contentsOfFile: path, encoding: .utf8))?.split(separator: "\n") ?? [] {
            let cells = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count >= 4, !cells[1].isEmpty, cells[1] != "Term", !cells[1].hasPrefix("---") else { continue }
            let names = cells[1].components(separatedBy: CharacterSet(charactersIn: "/,")).map { $0.trimmingCharacters(in: .whitespaces) }
            let meanings = cells[2].components(separatedBy: ", ")
            for (i, n) in names.enumerated() where !n.isEmpty {
                // "SPOC, EM, TAT" → "Single point of contact, engineering manager, turnaround time"
                let m = names.count > 1 && meanings.count == names.count ? meanings[i] : cells[2]
                out[n] = m
            }
        }
        cache = out; loadedAt = Date()
        return out
    }

    static func isFresh(_ term: String) -> Bool { UserDefaults.standard.integer(forKey: "glossary.shown." + term) < 2 }
    static func markShown(_ term: String) {
        UserDefaults.standard.set(UserDefaults.standard.integer(forKey: "glossary.shown." + term) + 1, forKey: "glossary.shown." + term)
    }

    /// Acronyms (2–10 capitals) in the text that the glossary knows.
    static func matches(in text: String) -> [(String, String)] {
        let t = terms()
        var seen = Set<String>(), out: [(String, String)] = []
        let re = try! NSRegularExpression(pattern: #"\b[A-Z][A-Z0-9]{1,9}\b"#)
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let r = Range(m.range, in: text) else { continue }
            let w = String(text[r])
            if let meaning = t[w], seen.insert(w).inserted { out.append((w, meaning)) }
        }
        return out
    }
}

// MARK: - Stakeholders (work facts only)

/// Who someone is at work, from the team brief and your own drafts. No personality, mood or
/// scoring: role and what they own, with where it came from.
enum Stakeholders {
    struct Info { var name: String; var first: String; var summary: String; var source: String; var drafts: Int }

    static func lookup(_ raw: String) -> Info? {
        let name = raw.trimmingCharacters(in: .whitespaces)
        guard name.count >= 3, !name.contains(","), name.split(separator: " ").count <= 4 else { return nil }   // skip group chats
        let first = String(name.split(separator: " ").first ?? "")
        let path = NSString(string: "~/.jarvis/knowledge/team.md").expandingTildeInPath
        guard let team = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        var summary: String?
        let lines = team.split(separator: "\n").map(String.init)
        // Full name wins. A first name alone counts only when exactly one person has it
        // (two Ivys must never borrow each other's role).
        let byFull = lines.filter { $0.localizedCaseInsensitiveContains(name) }
        let byFirst = lines.filter { first.count > 2 && ($0.contains("**\(first) ") || $0.hasPrefix("| \(first) ")) }
        let pick = !byFull.isEmpty ? byFull : (byFirst.count == 1 ? byFirst : [])
        for line in pick {
            if line.hasPrefix("|") {
                let c = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                if c.count >= 2 { summary = c.count >= 3 ? "\(c[0]) · \(c[1]). Owns \(c[2])" : "\(c[0]) · \(c[1])" }
            } else {
                summary = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: #"^[-*]\s*"#, with: "", options: .regularExpression)
            }
            break
        }
        guard var s = summary else { return nil }
        s = trimWords(s, 115)
        return Info(name: name, first: first, summary: s, source: "team.md", drafts: drafts(mentioning: first))
    }

    static func drafts(mentioning first: String) -> Int {
        guard first.count > 2,
              let d = FileManager.default.contents(atPath: NSString(string: "~/.jarvis/cards.json").expandingTildeInPath),
              let cards = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return 0 }
        return cards.filter { c in
            guard c["draft"] != nil else { return false }
            let blob = "\(c["title"] ?? "") \(c["body"] ?? "") \(c["draft"] ?? "")"
            return blob.localizedCaseInsensitiveContains(first)
        }.count
    }
}
