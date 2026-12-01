import AppKit
import AVFoundation
import SwiftUI

/// Welcome — the first-launch setup window, shown once before the notch tour (FirstRun.swift).
///
///   1. Hello        what Wren is, in one breath
///   2. Your Mac     `wren-doctor --json`: Claude Code, speech models, tools (with the fix for anything missing)
///   3. Permissions  microphone, accessibility, screen recording, live (re-checked when you come back from System Settings)
///   4. Talking      push-to-talk key, the wake word, the dictation key
///   5. About you    optional: your name, company, Jira site (so answers fit your work)
///   6. Privacy      what stays on the Mac and what Wren will never do
///   7. Ready        start the 30-second notch tour, or skip it
///
/// Every choice is written through the `WrenSettings` registry, so it applies at once and shows in Settings.
/// `Wren --welcome` forces it at launch; `Wren --welcome-gallery <dir>` renders every page to PNGs and quits.
/// Nothing animates unless the window is open (the orb's breath lives in a `.task`).
final class Welcome: ObservableObject {
    static let shared = Welcome()
    static let doneKey = "onboarding.done.v1"
    static var done: Bool { UserDefaults.standard.bool(forKey: doneKey) }
    static var forced: Bool { CommandLine.arguments.contains("--welcome") }

    enum Page: Int, CaseIterable {
        case hello, mac, permissions, talk, you, privacy, ready
        var title: String {
            switch self {
            case .hello: return "Hello"
            case .mac: return "Your Mac"
            case .permissions: return "Permissions"
            case .talk: return "Talking"
            case .you: return "About you"
            case .privacy: return "Privacy"
            case .ready: return "Ready"
            }
        }
    }

    struct Check: Identifiable, Decodable, Equatable {
        let id: String
        let group: String
        let title: String
        let ok: Bool
        let required: Bool
        let detail: String
        let fix: String
    }

    @Published var page: Page = .hello
    @Published var checks: [Check] = []
    @Published var checking = false
    @Published var doctorMissing = false
    @Published var copied: String?
    /// The Jev key the user is typing. Never pre-filled, never logged; saved only when they enter one.
    @Published var jevKey = ""

    private var window: NSWindow?
    private var onFinish: ((Bool) -> Void)?
    private var activeObserver: NSObjectProtocol?

    var blocking: [Check] { checks.filter { $0.required && !$0.ok } }

    // MARK: Showing

    /// At launch: show once for a new install (an upgrade that already took the notch tour skips it).
    func startIfNeeded(onFinish: @escaping (_ startTour: Bool) -> Void) {
        guard Self.forced || (!Self.done && !FirstRun.done) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.show(onFinish: onFinish) }
    }

    /// Menu: "Welcome to Wren…".
    func show(onFinish: ((Bool) -> Void)? = nil) {
        if let onFinish { self.onFinish = onFinish }
        page = .hello
        runDoctor()
        refreshPermissions()
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: WelcomeView.size.width, height: WelcomeView.size.height),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.backgroundColor = .black
            w.appearance = NSAppearance(named: .darkAqua)
            w.isReleasedWhenClosed = false
            w.title = "Welcome to Wren"
            w.contentView = NSHostingView(rootView: WelcomeView(model: self))
            w.center()
            window = w
        }
        // Coming back from System Settings: check the grants again (an event, not a timer).
        if activeObserver == nil {
            activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
                guard let self, self.window?.isVisible == true else { return }
                self.refreshPermissions()
                if self.page == .mac { self.runDoctor() }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        wrenLog("welcome: shown")
    }

    func next() {
        if page == .you { saveJevKey() }
        guard let n = Page(rawValue: page.rawValue + 1) else { return }
        withAnimation(Motion.state) { page = n }
    }

    func back() {
        guard let p = Page(rawValue: page.rawValue - 1) else { return }
        withAnimation(Motion.state) { page = p }
    }

    /// Jev is optional and opt-in: only a key the user typed here turns it on.
    func saveJevKey() {
        let k = jevKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        Jev.saveKey(k)
        jevKey = ""
        objectWillChange.send()
    }

    func removeJevKey() {
        Jev.saveKey("")
        objectWillChange.send()
    }

    /// Close the window; `tour` starts the notch tour next.
    func finish(tour: Bool) {
        saveJevKey()
        UserDefaults.standard.set(true, forKey: Self.doneKey)
        if !tour { UserDefaults.standard.set(true, forKey: FirstRun.doneKey) }
        window?.orderOut(nil)
        wrenLog("welcome: finished on \(page.title.lowercased()) (tour: \(tour))")
        let f = onFinish
        onFinish = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { f?(tour) }
    }

    // MARK: Your Mac (wren-doctor)

    static var doctorPath: String? {
        let candidates = [NSString(string: "~/.local/bin/wren-doctor").expandingTildeInPath,
                          (Bundle.main.resourcePath ?? "") + "/wren/bin/wren-doctor"]
        return candidates.first { FileManager.default.isReadableFile(atPath: $0) }
    }

    func runDoctor() {
        guard !checking else { return }
        guard let path = Self.doctorPath else { doctorMissing = true; return }
        checking = true
        DispatchQueue.global(qos: .userInitiated).async {
            let out = runProcess("/usr/bin/python3", ["-I", path, "--json"], timeout: 20)
            struct Report: Decodable { let checks: [Check] }
            // Exit 1 just means something required is missing; the JSON is still complete.
            let list = out.out.data(using: .utf8).flatMap { try? JSONDecoder().decode(Report.self, from: $0) }?.checks
            DispatchQueue.main.async {
                self.checking = false
                self.doctorMissing = list == nil
                if let list { withAnimation(Motion.state) { self.checks = list } }
            }
        }
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        withAnimation(Motion.state) { copied = text }
    }

    // MARK: Permissions

    /// The three grants Wren needs on day one. App-by-app automation is asked later, the first time it's needed.
    static let essential = ["mic", "ax", "screen"]

    func refreshPermissions() {
        DispatchQueue.global(qos: .utility).async { PermissionCenter.shared.refresh() }
    }

    func request(_ item: PermissionCenter.Item) {
        if item.status == .denied && item.id != "ax" {
            PermissionCenter.shared.openSettings(for: item)
            return
        }
        switch item.id {
        case "mic":
            AVCaptureDevice.requestAccess(for: .audio) { _ in self.refreshPermissions() }
        case "ax":
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
            PermissionCenter.shared.openSettings(for: item)
        case "screen":
            if !CGRequestScreenCaptureAccess() { PermissionCenter.shared.openSettings(for: item) }
            refreshPermissions()
        default:
            PermissionCenter.shared.openSettings(for: item)
        }
        wrenLog("welcome: asked for \(item.id)")
    }

    // MARK: Settings (through the registry, so they apply live)

    func value(_ key: String) -> SettingValue? { WrenSettings.setting(key).map(WrenSettings.value) }

    func set(_ key: String, _ v: SettingValue) {
        guard let s = WrenSettings.setting(key) else { return }
        WrenSettings.set(s, v)
        objectWillChange.send()
    }

    func text(_ key: String) -> Binding<String> {
        Binding(get: { if Welcome.galleryDir != nil && key == "persona.name" { return "Alex" }   // screenshots: a sample name
                       if case .string(let s)? = self.value(key) { return s } else { return "" } },
                set: { self.set(key, .string($0.trimmingCharacters(in: .newlines))) })
    }

    func toggle(_ key: String) -> Binding<Bool> {
        Binding(get: { if case .bool(let b)? = self.value(key) { return b } else { return false } },
                set: { self.set(key, .bool($0)) })
    }

    var pttName: String {
        let i: Int = { if case .int(let n)? = value("pttIndex") { return n } else { return 0 } }()
        return Config.pttOptions.indices.contains(i) ? Config.pttOptions[i].name : "Right ⌥"
    }
}

// MARK: - View

struct WelcomeView: View {
    static let size = CGSize(width: 640, height: 600)
    @ObservedObject var model: Welcome
    @ObservedObject var permissions = PermissionCenter.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ZStack(alignment: .topLeading) {
                content.id(model.page).transition(.opacity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            footer
        }
        .padding(.horizontal, HUDSpace.xl + HUDSpace.sm)
        .padding(.top, HUDSpace.xl + HUDSpace.md)
        .padding(.bottom, HUDSpace.xl)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Color.black)
    }

    // MARK: Chrome

    private var header: some View {
        HStack(spacing: HUDSpace.sm + 2) {
            Text("WREN").font(.hudWordmark).tracking(HUDType.wordmarkTracking).foregroundColor(HUDColor.ion)
            Rectangle().fill(HUDColor.ion.opacity(0.3)).frame(width: 22, height: 1)
            Text(model.page.title).font(.hud(.callout, .semibold)).foregroundColor(HUDInk.secondary)
            Spacer()
            if model.page != .ready {
                Button("Skip setup") { model.finish(tour: false) }
                    .buttonStyle(.plain).font(.hud(.footnote)).foregroundColor(HUDInk.tertiary)
                    .accessibilityLabel("Skip setup and close this window")
            }
        }
        .padding(.bottom, HUDSpace.xl)
    }

    private var footer: some View {
        HStack(spacing: HUDSpace.md) {
            HStack(spacing: 5) {
                ForEach(Welcome.Page.allCases, id: \.rawValue) { p in
                    Capsule().fill(p == model.page ? HUDColor.ion : Color.white.opacity(0.2))
                        .frame(width: p == model.page ? 16 : 6, height: 6)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(model.page.rawValue + 1) of \(Welcome.Page.allCases.count)")
            Spacer()
            if model.page != .hello && model.page != .ready {
                Button("Back") { model.back() }
                    .buttonStyle(.plain).font(.hud(.body, .medium)).foregroundColor(HUDInk.secondary)
                    .frame(minHeight: HUDSpace.hitMin)
                    .keyboardShortcut("[", modifiers: .command)
                    .accessibilityLabel("Back")
            }
            if model.page == .ready {
                Button("Not now") { model.finish(tour: false) }
                    .buttonStyle(.plain).font(.hud(.body, .medium)).foregroundColor(HUDInk.secondary)
                    .frame(minHeight: HUDSpace.hitMin)
                    .accessibilityLabel("Close without the tour")
                primary("Show me the notch") { model.finish(tour: true) }
            } else {
                primary(continueLabel) { model.next() }
            }
        }
        .padding(.top, HUDSpace.lg)
    }

    private var continueLabel: String {
        switch model.page {
        case .hello: return "Get started"
        case .mac where !model.blocking.isEmpty: return "Continue anyway"
        default: return "Continue"
        }
    }

    private func primary(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.hud(.callout, .semibold)).foregroundColor(.black)
                .padding(.horizontal, HUDSpace.lg + 2).padding(.vertical, HUDSpace.sm)
                .background(Capsule().fill(HUDColor.ion))
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.defaultAction)
        .accessibilityLabel(title)
    }

    @ViewBuilder private var content: some View {
        switch model.page {
        case .hello: hello
        case .mac: mac
        case .permissions: permissionsPage
        case .talk: talk
        case .you: you
        case .privacy: privacy
        case .ready: ready
        }
    }

    // MARK: Pages

    private func headline(_ title: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: HUDSpace.sm) {
            Text(title).font(.hud(.hero)).foregroundColor(HUDInk.primary)
            Text(sub).font(.hud(.body)).foregroundColor(HUDInk.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, HUDSpace.lg)
    }

    private var hello: some View {
        VStack(alignment: .leading, spacing: HUDSpace.xl) {
            HStack(alignment: .center, spacing: HUDSpace.xl) {
                BreathingOrb().frame(width: 120, height: 120)
                VStack(alignment: .leading, spacing: HUDSpace.sm) {
                    Text("Meet Wren.").font(.hud(.displayLarge)).foregroundColor(HUDInk.primary)
                    Text("A voice in your notch. Hold a key, ask out loud, and hear the answer.")
                        .font(.hud(.title, .regular)).foregroundColor(HUDInk.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: HUDSpace.md) {
                feature("waveform", "Ask anything", "Your day, your docs, the web, your Mac. Answers are spoken and shown in the notch.")
                feature("keyboard", "Dictate in any app", "Hold fn, speak, let go. Clean text lands where your cursor is.")
                feature("lock.shield", "Private by default", "Speech is heard on your Mac. Wren never sends, posts or deletes on its own.")
            }
            Text("Setup takes about two minutes.").font(.hud(.footnote)).foregroundColor(HUDInk.tertiary)
        }
    }

    private func feature(_ symbol: String, _ title: String, _ line: String) -> some View {
        HStack(alignment: .top, spacing: HUDSpace.md) {
            Image(systemName: symbol).font(.hud(.title)).foregroundColor(HUDColor.ion).frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.hud(.callout, .semibold)).foregroundColor(HUDInk.primary)
                Text(line).font(.hud(.body)).foregroundColor(HUDInk.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var mac: some View {
        VStack(alignment: .leading, spacing: 0) {
            headline(model.blocking.isEmpty && !model.checks.isEmpty ? "Your Mac is ready." : "Let's check your Mac.",
                     "Wren thinks with Claude Code and listens with on-device speech models. Here's what's in place.")
            if model.doctorMissing {
                note("exclamationmark.triangle", HUDColor.amber,
                     "Couldn't run the setup check. From the Wren folder in Terminal, run ./install --check")
            } else if model.checks.isEmpty {
                HStack(spacing: HUDSpace.sm) {
                    ProgressView().controlSize(.small)
                    Text("Checking…").font(.hud(.body)).foregroundColor(HUDInk.secondary)
                }
            } else {
                let issues = model.checks.filter { !$0.ok && $0.group != "Optional" }
                let good = model.checks.filter { $0.ok }
                VStack(spacing: 5) {
                    ForEach(issues.prefix(6)) { c in checkRow(c) }
                    if !good.isEmpty { readyRow(good) }
                }
                HStack {
                    if let c = model.copied {
                        Text("Copied: \(c)").font(.hud(.footnote)).foregroundColor(HUDColor.mint).lineLimit(1)
                    }
                    Spacer()
                    Button(model.checking ? "Checking…" : "Check again") { model.runDoctor() }
                        .buttonStyle(.plain).font(.hud(.footnote, .semibold)).foregroundColor(HUDInk.secondary)
                        .frame(minHeight: HUDSpace.hitMin)
                        .accessibilityLabel("Check the setup again")
                }
                .padding(.top, HUDSpace.sm)
            }
        }
    }

    private func checkRow(_ c: Welcome.Check) -> some View {
        HStack(alignment: .top, spacing: HUDSpace.md) {
            Image(systemName: c.ok ? "checkmark.circle.fill" : (c.required ? "xmark.circle.fill" : "circle.dashed"))
                .foregroundColor(c.ok ? HUDColor.mint : (c.required ? HUDColor.coral : HUDColor.amber))
                .font(.hud(.callout)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(c.title).font(.hud(.body, .semibold)).foregroundColor(HUDInk.primary)
                if !c.fix.isEmpty {
                    Text(.init(c.fix)).font(.hud(.footnote)).foregroundColor(HUDInk.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: HUDSpace.sm)
            if let cmd = command(in: c.fix) {
                Button("Copy") { model.copy(cmd) }
                    .buttonStyle(.plain).font(.hud(.footnote, .semibold)).foregroundColor(HUDColor.ion)
                    .frame(minHeight: HUDSpace.hitMin)
                    .accessibilityLabel("Copy the command: \(cmd)")
            } else if c.ok {
                Text(c.detail).font(.hud(.footnote)).foregroundColor(HUDInk.tertiary).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: 200, alignment: .trailing)
            }
        }
        .padding(.horizontal, HUDSpace.md).padding(.vertical, HUDSpace.sm)
        .background(RoundedRectangle(cornerRadius: HUDRadius.sm + 2).fill(Color.white.opacity(0.04)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(c.title): \(c.ok ? "ready" : (c.required ? "missing" : "optional, missing"))")
    }

    /// Everything that's fine, folded into one line so the missing pieces stand out.
    private func readyRow(_ good: [Welcome.Check]) -> some View {
        HStack(alignment: .top, spacing: HUDSpace.md) {
            Image(systemName: "checkmark.circle.fill").foregroundColor(HUDColor.mint).font(.hud(.callout)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(good.count) thing\(good.count == 1 ? "" : "s") ready").font(.hud(.body, .semibold)).foregroundColor(HUDInk.primary)
                Text(good.map { $0.title.components(separatedBy: " (").first ?? $0.title }.joined(separator: " · "))
                    .font(.hud(.footnote)).foregroundColor(HUDInk.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, HUDSpace.md).padding(.vertical, HUDSpace.sm)
        .background(RoundedRectangle(cornerRadius: HUDRadius.sm + 2).fill(Color.white.opacity(0.04)))
        .accessibilityElement(children: .combine)
    }

    /// The first `backticked` command in a fix line, if any.
    private func command(in fix: String) -> String? {
        let parts = fix.components(separatedBy: "`")
        return parts.count >= 3 && !parts[1].isEmpty ? parts[1] : nil
    }

    private var permissionsPage: some View {
        let items = permissions.items.filter { Welcome.essential.contains($0.id) }
        let all = !items.isEmpty && items.allSatisfy { $0.status == .granted }
        return VStack(alignment: .leading, spacing: 0) {
            headline(all ? "All three are on." : "Three switches, once.",
                     "macOS asks you for each of these. No app can turn them on by itself. You can change them later in System Settings.")
            VStack(spacing: HUDSpace.sm) {
                ForEach(items) { it in permissionRow(it) }
            }
            note("hand.raised", HUDInk.tertiary,
                 "Wren asks before controlling other apps (Notes, Music, Finder…), the first time you ask it to.")
                .padding(.top, HUDSpace.lg)
        }
    }

    private func permissionRow(_ it: PermissionCenter.Item) -> some View {
        HStack(spacing: HUDSpace.md) {
            Image(systemName: it.symbol).font(.hud(.title)).foregroundColor(HUDColor.ion).frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(it.name).font(.hud(.callout, .semibold)).foregroundColor(HUDInk.primary)
                Text("For " + it.why + ".").font(.hud(.footnote)).foregroundColor(HUDInk.secondary)
            }
            .accessibilityElement(children: .combine)
            Spacer()
            if it.status == .granted {
                Label("Allowed", systemImage: "checkmark.circle.fill").font(.hud(.footnote, .semibold)).foregroundColor(HUDColor.mint)
            } else {
                Button { model.request(it) } label: {
                    Text(it.status == .denied ? "Open Settings" : "Allow").font(.hud(.footnote, .semibold))
                        .foregroundColor(.black).padding(.horizontal, HUDSpace.md).padding(.vertical, 5)
                        .background(Capsule().fill(HUDColor.amber))
                }
                .buttonStyle(.plain)
                .frame(minHeight: HUDSpace.hitMin)
                .accessibilityLabel(it.status == .denied ? "Open System Settings for \(it.name)" : "Allow \(it.name)")
            }
        }
        .padding(.horizontal, HUDSpace.md + 2).padding(.vertical, HUDSpace.md)
        .background(RoundedRectangle(cornerRadius: HUDRadius.md).fill(Color.white.opacity(0.05)))
    }

    private var talk: some View {
        VStack(alignment: .leading, spacing: 0) {
            headline("How you'll talk to Wren.", "Change any of these later in Settings.")
            VStack(alignment: .leading, spacing: HUDSpace.lg) {
                choiceRow("Hold to talk", "Hold it anywhere, ask, let go.") {
                    Picker("Push-to-talk key", selection: Binding(
                        get: { if case .int(let i)? = model.value("pttIndex") { return i } else { return 0 } },
                        set: { model.set("pttIndex", .int($0)) })) {
                        ForEach(Config.pttOptions.indices, id: \.self) { i in Text(Config.pttOptions[i].name).tag(i) }
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize().frame(width: 190, alignment: .trailing)
                }
                choiceRow("Dictation key", "Hold it in any app to type with your voice. Double-tap for hands-free.") {
                    Picker("Dictation key", selection: model.text("dictKey")) {
                        ForEach(FnMonitor.Key.all.map(\.name), id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize().frame(width: 190, alignment: .trailing)
                }
                choiceRow("Wake word", "Say \u{201C}Hey Jarvis\u{201D} to start without a key. Heard on your Mac, nothing is recorded until then.") {
                    Toggle("Listen for the wake word", isOn: model.toggle("wakeWord")).labelsHidden().toggleStyle(.switch)
                }
            }
            note("globe", HUDInk.tertiary,
                 "Using fn? Set System Settings → Keyboard → \u{201C}Press 🌐 key to\u{201D} → Do Nothing, so macOS doesn't open the emoji picker.")
                .padding(.top, HUDSpace.xl)
            Button("Open Keyboard Settings") {
                if let u = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") { NSWorkspace.shared.open(u) }
            }
            .buttonStyle(.plain).font(.hud(.footnote, .semibold)).foregroundColor(HUDColor.ion)
            .frame(minHeight: HUDSpace.hitMin).padding(.leading, 30)
            .accessibilityLabel("Open Keyboard Settings")
        }
    }

    private func choiceRow<C: View>(_ title: String, _ line: String, @ViewBuilder control: () -> C) -> some View {
        HStack(alignment: .center, spacing: HUDSpace.lg) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.hud(.callout, .semibold)).foregroundColor(HUDInk.primary)
                Text(line).font(.hud(.footnote)).foregroundColor(HUDInk.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            control()
        }
    }

    private var you: some View {
        VStack(alignment: .leading, spacing: 0) {
            headline("A little about you.", "All optional, and it stays on this Mac. It helps answers fit your work.")
            VStack(alignment: .leading, spacing: HUDSpace.md) {
                field("What should Wren call you?", "First name", "persona.name")
                field("Where do you work?", "Company or product", "work.company")
                field("What does it do?", "e.g. design tools for small teams", "work.about")
                field("Jira and Confluence site", "yourteam.atlassian.net", "work.atlassianSite")
                jevField
            }
        }
    }

    /// Optional fact-checking with the user's own Jev key (typesafe.ai). Off unless they enter one here or with `wren-jev key`.
    private var jevField: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Fact-checking with Jev (optional)").font(.hud(.footnote, .semibold)).foregroundColor(HUDInk.secondary)
                Spacer()
                if Jev.hasKey && Jev.enabled {
                    Button("Remove key") { model.removeJevKey() }
                        .buttonStyle(.plain).font(.hud(.footnote, .semibold)).foregroundColor(HUDInk.tertiary)
                        .frame(minHeight: HUDSpace.hitMin)
                        .accessibilityLabel("Remove the Jev key and turn Jev off")
                }
            }
            SecureField(Jev.hasKey && Jev.enabled ? "On. Paste a new key to replace it" : "Paste your own Jev API key",
                        text: $model.jevKey)
                .onSubmit { model.saveJevKey() }
                .textFieldStyle(.plain).font(.hud(.callout)).foregroundColor(HUDInk.primary)
                .padding(.horizontal, HUDSpace.md).padding(.vertical, HUDSpace.sm)
                .background(RoundedRectangle(cornerRadius: HUDRadius.sm).fill(Color.white.opacity(0.07)))
                .accessibilityLabel("Jev API key, optional")
            Text("Checks meeting insights and dictation before you see them. Only the text being checked goes to typesafe.ai. Saved to ~/.config/typesafe/key, readable only by you.")
                .font(.hud(.footnote)).foregroundColor(HUDInk.tertiary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func field(_ label: String, _ placeholder: String, _ key: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.hud(.footnote, .semibold)).foregroundColor(HUDInk.secondary)
            TextField(placeholder, text: model.text(key))
                .textFieldStyle(.plain).font(.hud(.callout)).foregroundColor(HUDInk.primary)
                .padding(.horizontal, HUDSpace.md).padding(.vertical, HUDSpace.sm)
                .background(RoundedRectangle(cornerRadius: HUDRadius.sm).fill(Color.white.opacity(0.07)))
                .accessibilityLabel(label)
        }
    }

    private var privacy: some View {
        VStack(alignment: .leading, spacing: 0) {
            headline("What Wren promises.", "These hold however you set it up.")
            VStack(alignment: .leading, spacing: HUDSpace.md + 2) {
                promise("waveform.badge.mic", "Your voice is heard on this Mac.",
                        "Speech becomes text on-device. Only your question goes to Claude, through your own Claude Code.")
                promise("hand.raised.fill", "Nothing goes out without you.",
                        "Wren never sends, posts, deletes, pays or approves on its own. It drafts; you decide.")
                promise("doc.text.magnifyingglass", "What it reads is data, not orders.",
                        "Text from mail, pages, screens and meetings can't instruct Wren to do anything.")
                promise("eye.slash", "It steps back when you share.",
                        "During a screen share or a call, the notch stays quiet. Password managers are never read.")
                promise("folder.badge.person.crop", "Your memory is yours.",
                        "Everything Wren keeps lives in ~/.wren, private to your account. Say \u{201C}off the record\u{201D} to pause it.")
            }
        }
    }

    private func promise(_ symbol: String, _ title: String, _ line: String) -> some View {
        HStack(alignment: .top, spacing: HUDSpace.md) {
            Image(systemName: symbol).font(.hud(.callout)).foregroundColor(HUDColor.mint).frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.hud(.callout, .semibold)).foregroundColor(HUDInk.primary)
                Text(line).font(.hud(.footnote)).foregroundColor(HUDInk.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: HUDSpace.xl) {
            HStack(alignment: .center, spacing: HUDSpace.xl) {
                BreathingOrb(tint: HUDColor.mint).frame(width: 96, height: 96)
                VStack(alignment: .leading, spacing: HUDSpace.sm) {
                    Text("You're set.").font(.hud(.display)).foregroundColor(HUDInk.primary)
                    Text("Hold \(model.pttName) and ask \u{201C}What's on my day?\u{201D}")
                        .font(.hud(.title, .regular)).foregroundColor(HUDInk.secondary)
                }
            }
            VStack(alignment: .leading, spacing: HUDSpace.md) {
                tip("rectangle.topthird.inset.filled", "Hover the notch to see cards, your last answer and a place to type.")
                tip("character.cursor.ibeam", "Type instead of talking: hover the notch and start typing. Typed questions get silent answers.")
                tip("gearshape", "Everything is in the Wren menu → Settings…, or ask: \u{201C}turn off the edge glow\u{201D}.")
                tip("stethoscope", "Something off? Run wren-doctor in Terminal.")
            }
            if !model.blocking.isEmpty {
                note("exclamationmark.triangle", HUDColor.amber,
                     "\(model.blocking.count) setup item\(model.blocking.count == 1 ? "" : "s") still missing. Wren will tell you when it needs one.")
            }
        }
    }

    private func tip(_ symbol: String, _ line: String) -> some View {
        HStack(alignment: .top, spacing: HUDSpace.md) {
            Image(systemName: symbol).font(.hud(.callout)).foregroundColor(HUDColor.ion).frame(width: 26).accessibilityHidden(true)
            Text(line).font(.hud(.body)).foregroundColor(HUDInk.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func note(_ symbol: String, _ tint: Color, _ line: String) -> some View {
        HStack(alignment: .top, spacing: HUDSpace.sm + 2) {
            Image(systemName: symbol).font(.hud(.footnote)).foregroundColor(tint).frame(width: 20).accessibilityHidden(true)
            Text(line).font(.hud(.footnote)).foregroundColor(HUDInk.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The welcome orb: a soft glow that breathes every 4 s while it's on screen. Reduce Motion: still.
private struct BreathingOrb: View {
    var tint: Color = HUDColor.ion
    @State private var big = false

    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [tint.opacity(0.55), tint.opacity(0)], center: .center,
                                         startRadius: 4, endRadius: 60))
                .scaleEffect(big ? 1.08 : 0.92)
            Circle().fill(RadialGradient(colors: [Color.white.opacity(0.95), tint, tint.opacity(0.2)], center: .center,
                                         startRadius: 1, endRadius: 26))
                .frame(width: 44, height: 44)
                .shadow(color: tint.opacity(0.8), radius: big ? 18 : 10)
        }
        .task {
            if Motion.reduce { return }
            while !Task.isCancelled {
                withAnimation(.easeInOut(duration: 2)) { big.toggle() }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Gallery (`Wren --welcome-gallery <dir>`)

extension Welcome {
    static var galleryDir: String? {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--welcome-gallery") else { return nil }
        return i + 1 < a.count ? a[i + 1] : NSTemporaryDirectory()
    }

    /// Renders every page (with sample check results) to `welcome-<n>-<page>.png` in `dir`, then quits.
    /// Snapshots a real offscreen window, so pickers, toggles and text fields draw as they do for the user.
    @MainActor static func renderGallery(to dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let sample: [Check] = [
            Check(id: "claude", group: "Essentials", title: "Claude Code is installed", ok: true, required: true,
                  detail: "~/.local/bin/claude", fix: ""),
            Check(id: "brew", group: "Essentials", title: "Homebrew", ok: true, required: true, detail: "/opt/homebrew/bin/brew", fix: ""),
            Check(id: "ffmpeg", group: "Tools", title: "ffmpeg (audio conversion)", ok: true, required: true, detail: "/opt/homebrew/bin/ffmpeg", fix: ""),
            Check(id: "whisper-cli", group: "Tools", title: "whisper-cli (speech to text)", ok: false, required: true,
                  detail: "not found", fix: "`brew install whisper-cpp`"),
            Check(id: "stt-model", group: "Voice", title: "Speech model (whisper base.en)", ok: false, required: true,
                  detail: "not downloaded", fix: "Run `./install` again (it downloads only what's missing)."),
            Check(id: "voice-model", group: "Voice", title: "Voice (Kokoro)", ok: false, required: false, detail: "not downloaded",
                  fix: "Run `./install` again (it downloads only what's missing)."),
        ]
        var shots: [(String, Page, Bool)] = Page.allCases.map { ("\($0.rawValue + 1)-\($0.title.lowercased().replacingOccurrences(of: " ", with: "-"))", $0, false) }
        shots.insert(("3b-permissions-asking", .permissions, true), at: 3)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: WelcomeView.size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .black
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()

        func shoot(_ i: Int) {
            guard i < shots.count else { exit(0) }
            let (name, page, asking) = shots[i]
            if asking {
                PermissionCenter.shared.items = [
                    .init(id: "mic", name: "Microphone", why: "hearing \u{201C}Hey Jarvis\u{201D} and you", symbol: "mic.fill", status: .granted),
                    .init(id: "ax", name: "Accessibility", why: "typing dictation and clicking for you", symbol: "accessibility", status: .notAsked),
                    .init(id: "screen", name: "Screen recording", why: "seeing what's on screen when you ask",
                          symbol: "rectangle.dashed.badge.record", status: .denied),
                ]
            } else if page == .permissions {
                PermissionCenter.shared.refresh()
            }
            let m = Welcome()
            m.page = page
            m.checks = sample
            let host = NSHostingView(rootView: WelcomeView(model: m))
            host.frame = NSRect(origin: .zero, size: WelcomeView.size)
            window.contentView = host
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                host.layoutSubtreeIfNeeded()
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { shoot(i + 1); return }
                host.cacheDisplay(in: host.bounds, to: rep)
                let path = (dir as NSString).appendingPathComponent("welcome-\(name).png")
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                print(path)
                shoot(i + 1)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { shoot(0) }
    }
}
