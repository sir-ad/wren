// Wren Settings: every setting in WrenSettings.all, grouped by section, searchable, live.
// Replaces the old five-row Preferences window (its login item and model downloads live on here).

import AppKit
import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()
    private var window: NSWindow?
    private let model = SettingsModel()

    func show(section: SettingSection? = nil) {
        if window == nil { build() }
        if let section { model.page = WrenSettings.page(for: section); model.query = "" }
        model.refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func build() {
        let host = NSHostingController(rootView: SettingsRoot(model: model))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 560),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "Wren Settings"
        // Never visible in a screen share (the --settings-only preview allows capture, for screenshots).
        w.sharingType = CommandLine.arguments.contains("--settings-only") ? .readOnly : .none
        w.contentViewController = host
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.setContentSize(NSSize(width: 820, height: 560))
        w.minSize = NSSize(width: 680, height: 420)
        w.setFrameAutosaveName("WrenSettings")
        w.center()
        window = w
        SettingsSnapshot.after(window: w, model: model)   // --settings-only --png: read back and quit (SettingsPages.swift)
    }
}

final class SettingsModel: ObservableObject {
    /// A section's everyday settings, or the Advanced page (SettingsPages.swift).
    @Published var page: SettingsPage = .section(.general)
    @Published var query = ""
    @Published var tick = 0
    @Published var status = ""
    private var observers: [NSObjectProtocol] = []

    init() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: WrenSettings.changed, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        // Menu toggles write UserDefaults directly; keep the window in step with them too.
        observers.append(nc.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
    }

    func refresh() { tick &+= 1 }

    var visible: [(SettingSection, [WrenSetting])] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty {
            switch page {
            case .section(let sec): return [(sec, WrenSettings.all.filter { $0.section == sec && !$0.advanced })]
            case .advanced:
                return SettingSection.allCases.compactMap { sec in
                    let rows = WrenSettings.all.filter { $0.section == sec && $0.advanced }
                    return rows.isEmpty ? nil : (sec, rows)
                }
            }
        }
        let words = q.split(separator: " ").map(String.init)
        let hits = WrenSettings.all.filter { s in
            let hay = "\(s.title) \(s.help) \(s.key) \(s.keywords) \(s.section.rawValue)".lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
        return SettingSection.allCases.compactMap { sec in
            let rows = hits.filter { $0.section == sec }
            return rows.isEmpty ? nil : (sec, rows)
        }
    }

    func binding(_ s: WrenSetting) -> Binding<SettingValue> {
        Binding(get: { _ = self.tick; return WrenSettings.value(s) },
                set: { WrenSettings.set(s, $0) })
    }
}

// MARK: - Views

struct SettingsRoot: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        NavigationSplitView {
            List(WrenSettings.pages, id: \.self, selection: Binding(get: { model.page }, set: { if let p = $0 { model.page = p; model.query = "" } })) { p in
                Label(p.title, systemImage: p.symbol).tag(p)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
            .safeAreaInset(edge: .bottom) { SettingsFooter(model: model) }
        } detail: {
            SettingsDetail(model: model)
        }
        .searchable(text: $model.query, placement: .sidebar, prompt: "Search settings")
        .frame(minWidth: 680, minHeight: 420)
    }
}

struct SettingsDetail: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let groups = model.visible
        Form {
            if groups.isEmpty {
                Text("No setting matches \u{201C}\(model.query)\u{201D}.").foregroundStyle(.secondary)
            }
            let advanced = model.query.isEmpty && model.page == .advanced
            if advanced {
                Text("Everything else, by section. Search finds these too, and wren-config lists and sets them.")
                    .foregroundStyle(.secondary)
            }
            ForEach(groups.filter { !$0.1.isEmpty }, id: \.0) { sec, rows in
                Section {
                    ForEach(rows) { s in SettingRow(setting: s, model: model) }
                    if model.query.isEmpty && !advanced { SectionExtras(section: sec, model: model) }
                } header: {
                    if !model.query.isEmpty || advanced { Text(sec.rawValue) }
                }
            }
            if model.query.isEmpty && model.page == .section(.files) { FilesSection() }
        }
        .formStyle(.grouped)
        .navigationTitle(model.query.isEmpty ? model.page.title : "Search")
    }
}

struct SettingRow: View {
    let setting: WrenSetting
    @ObservedObject var model: SettingsModel

    var body: some View {
        let b = model.binding(setting)
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                control(b)
                if !WrenSettings.isDefault(setting) {
                    Button { WrenSettings.reset(setting) } label: { Image(systemName: "arrow.uturn.backward.circle") }
                        .buttonStyle(.borderless).help("Reset to default (\(setting.defaultValue.display))")
                }
            }
            HStack(spacing: 6) {
                Text(setting.help).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                guardBadge
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Copy key (\(setting.key))") {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(setting.key, forType: .string)
            }
            Button("Reset to default") { WrenSettings.reset(setting) }
        }
    }

    @ViewBuilder private var guardBadge: some View {
        switch setting.guardLevel {
        case .locked:
            Label("Only you", systemImage: "lock.fill").labelStyle(.titleAndIcon).font(.caption2).foregroundStyle(.orange)
                .help("Wren can't change this by voice. Only you can, here or at a terminal.")
        case .offOnly:
            Label("Wren can turn off", systemImage: "hand.raised").font(.caption2).foregroundStyle(.secondary)
                .help("Wren may turn this off when you ask, but only you can turn it back on.")
        case .open:
            EmptyView()
        }
    }

    @ViewBuilder private func control(_ b: Binding<SettingValue>) -> some View {
        switch setting.kind {
        case .toggle:
            Toggle(setting.title, isOn: Binding(get: { if case .bool(let v) = b.wrappedValue { return v }; return false },
                                                set: { b.wrappedValue = .bool($0) }))
        case .choice:
            Picker(setting.title, selection: Binding(get: { b.wrappedValue.display }, set: { b.wrappedValue = .string($0) })) {
                ForEach(setting.options) { Text($0.label).tag($0.value) }
            }
        case .intChoice(let opts):
            Picker(setting.title, selection: Binding(get: { b.wrappedValue.display }, set: { b.wrappedValue = .int(Int($0) ?? 0) })) {
                ForEach(opts) { Text($0.label).tag($0.value) }
            }
        case .number(let lo, let hi, let step, let unit):
            let v = Binding<Double>(get: { if case .double(let x) = b.wrappedValue { return x }; return lo },
                                    set: { b.wrappedValue = .double(min(hi, max(lo, ($0 / step).rounded() * step))) })
            HStack {
                Text(setting.title)
                Spacer()
                Slider(value: v, in: lo...hi, step: step).frame(maxWidth: 220)
                Text(SettingValue.double(v.wrappedValue).display + unit).monospacedDigit().frame(minWidth: 44, alignment: .trailing)
            }
        case .text(let placeholder):
            TextSettingField(title: setting.title, placeholder: placeholder, value: b)
        }
    }
}

/// Commits on Return or when focus leaves, not per keystroke (some keys restart Claude).
struct TextSettingField: View {
    let title: String
    let placeholder: String
    @Binding var value: SettingValue
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $draft, prompt: Text(placeholder))
            .focused($focused)
            .onAppear { draft = value.display }
            .onChange(of: value) { draft = $0.display }
            .onSubmit(commit)
            .onChange(of: focused) { if !$0 { commit() } }
    }

    private func commit() {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if t != value.display { value = .string(t) }
    }
}

// MARK: - Per-section extras that aren't plain UserDefaults

struct SectionExtras: View {
    let section: SettingSection
    @ObservedObject var model: SettingsModel

    var body: some View {
        switch section {
        case .general: LoginItemRow()
        case .dictation: ModelDownloads(model: model)
        case .visuals: GlowStylePicker()
        case .teleprompter:
            HStack {
                Button("Show / Hide Teleprompter") { PrompterController.shared.toggle() }
                Button("Edit Script…") { PrompterController.shared.openEditor() }
                Spacer()
                Text("⌃⌥⌘P").font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        case .voice:
            Button("Edit pronunciations…") { openFile("~/.wren/pronounce.txt", seed: "# word = how to say it\n") }
        default: EmptyView()
        }
    }
}

/// Three swatches for `glowStyle`: each shows its done and needsYou colours. Hovering fires a `.done`
/// preview in that style (via the cue notification the running app already listens for); clicking saves it.
struct GlowStylePicker: View {
    @State private var selected = GlowStyle(rawValue: UserDefaults.standard.string(forKey: "glowStyle") ?? "") ?? .aurora

    var body: some View {
        HStack(spacing: 14) {
            Text("Style")
            ForEach(GlowStyle.allCases, id: \.self) { style in
                Button {
                    selected = style
                    if let s = WrenSettings.setting("glowStyle") { WrenSettings.set(s, .string(style.rawValue)) }
                } label: {
                    VStack(spacing: 4) {
                        HStack(spacing: 3) {
                            Capsule().fill(style.color(.done)).frame(width: 14, height: 3)
                            Capsule().fill(style.color(.needsYou)).frame(width: 14, height: 3)
                        }
                        .padding(.vertical, 6).padding(.horizontal, 8)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.85)))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected == style ? Color.accentColor : .clear, lineWidth: 2))
                        Text(style.label).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .help("Preview \(style.label) on hover; click to use it")
                .onHover { inside in
                    GlowStyle.preview = inside ? style : nil
                    if inside {
                        DistributedNotificationCenter.default().postNotificationName(LightCue.notification, object: LightCue.done.rawValue, userInfo: nil, deliverImmediately: true)
                    }
                }
            }
            Spacer()
        }
        .padding(.vertical, 2)
        .onReceive(NotificationCenter.default.publisher(for: WrenSettings.changed)) { _ in
            selected = GlowStyle(rawValue: UserDefaults.standard.string(forKey: "glowStyle") ?? "") ?? .aurora
        }
    }
}

struct LoginItemRow: View {
    @State private var on = SMAppService.mainApp.status == .enabled
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle("Start Wren at login", isOn: Binding(get: { on }, set: { want in
                do { if want { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }; error = "" }
                catch { self.error = error.localizedDescription }
                on = SMAppService.mainApp.status == .enabled
            }))
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
        }
    }
}

struct ModelDownloads: View {
    @ObservedObject var model: SettingsModel
    @State private var busy = false
    private static let files: [(String, String)] = [
        ("English base (142 MB)", "ggml-base.en.bin"),
        ("Multilingual base (148 MB)", "ggml-base.bin"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Download a fallback model:")
                ForEach(Self.files, id: \.1) { title, file in
                    Button(title) { download(file) }.disabled(busy)
                }
            }
            if !model.status.isEmpty { Text(model.status).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Button("Edit vocabulary…") { Vocabulary.ensureFile(); NSWorkspace.shared.open(URL(fileURLWithPath: Vocabulary.file)) }
                Button("Open Keyboard Settings (🌐 key)…") {
                    if let u = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") { NSWorkspace.shared.open(u) }
                }
            }
        }
    }

    private func download(_ file: String) {
        let dest = Config.modelsDir + "/" + file
        let key = WrenSettings.setting("whisperModel")!
        if FileManager.default.fileExists(atPath: dest) {
            WrenSettings.set(key, .string(dest)); model.status = "\(file) already downloaded; selected."; return
        }
        guard let url = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(file)") else { return }
        busy = true; model.status = "Downloading \(file)…"
        URLSession.shared.downloadTask(with: url) { tmp, _, err in
            var msg = "Download failed: \(err?.localizedDescription ?? "unknown error")"
            if let tmp, err == nil {
                try? FileManager.default.createDirectory(atPath: Config.modelsDir, withIntermediateDirectories: true)
                try? FileManager.default.removeItem(atPath: dest)
                do { try FileManager.default.moveItem(at: tmp, to: URL(fileURLWithPath: dest)); msg = "\(file) ready." }
                catch { msg = "Save failed: \(error.localizedDescription)" }
            }
            DispatchQueue.main.async {
                busy = false; model.status = msg
                if msg.hasSuffix("ready.") { WrenSettings.set(key, .string(dest)) }
            }
        }.resume()
    }
}

struct FilesSection: View {
    private let items: [(String, String, String)] = [
        ("Vocabulary (names and jargon for speech recognition)", "~/.wren/vocabulary.txt", "text.book.closed"),
        ("Pronunciations", "~/.wren/pronounce.txt", "speaker.wave.2"),
        ("What Wren remembers", "~/.wren/memory/MEMORY.md", "brain.head.profile"),
        ("Team & product brief", "~/.wren/knowledge/brief.md", "person.3"),
        ("Knowledge folder", "~/.wren/knowledge", "folder"),
        ("Activity log", "~/.wren/wren.log", "doc.plaintext"),
        ("Actions audit log", "~/.wren/actions.log", "checklist"),
        ("Everything Wren keeps (~/.wren)", "~/.wren", "externaldrive"),
    ]

    var body: some View {
        EnergySection()
        Section("Files Wren reads") {
            ForEach(items, id: \.1) { title, path, symbol in
                HStack {
                    Label(title, systemImage: symbol)
                    Spacer()
                    Text(path).font(.caption.monospaced()).foregroundStyle(.secondary)
                    Button("Open") { openFile(path) }
                }
            }
        }
        Section("Command line") {
            Text("Everything here is also available as `wren-config` (list, find, get, set, toggle, reset, export, import). Wren uses it when you ask by voice: \u{201C}turn off the edge glow\u{201D}.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SettingsFooter: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        HStack {
            Menu {
                Button("Export settings…", action: export)
                Button("Import settings…", action: importFile)
                Divider()
                Button("Reset all to defaults…", role: .destructive, action: resetAll)
            } label: { Label("More", systemImage: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize()
            Spacer()
        }
        .padding(10)
    }

    private func export() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "wren-settings.json"
        p.allowedContentTypes = [.json]
        guard p.runModal() == .OK, let url = p.url else { return }
        try? WrenSettings.exportJSON().write(to: url)
        model.status = "Exported to \(url.lastPathComponent)."
    }

    private func importFile() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.json]
        guard p.runModal() == .OK, let url = p.url, let data = try? Data(contentsOf: url) else { return }
        let skipped = WrenSettings.importJSON(data)
        model.status = skipped.isEmpty ? "Imported." : "Imported; skipped \(skipped.joined(separator: ", "))."
    }

    private func resetAll() {
        let a = NSAlert()
        a.messageText = "Reset every Wren setting to its default?"
        a.informativeText = "Your files (vocabulary, memory, knowledge) are not touched."
        a.addButton(withTitle: "Reset"); a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn { WrenSettings.resetAll() }
    }
}

private func openFile(_ path: String, seed: String = "") {
    let p = NSString(string: path).expandingTildeInPath
    let fm = FileManager.default
    if !fm.fileExists(atPath: p), path.contains(".") {
        try? fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        fm.createFile(atPath: p, contents: Data(seed.utf8), attributes: [.posixPermissions: 0o600])
    }
    NSWorkspace.shared.open(URL(fileURLWithPath: p))
}
