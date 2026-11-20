// Preferences window — push-to-talk key, TTS voice, whisper model
// (with in-app downloads, incl. multilingual), Claude CLI args, login item.

import AppKit
import AVFoundation
import ServiceManagement

final class PreferencesController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let keyPopup = NSPopUpButton()
    private let voicePopup = NSPopUpButton()
    private let modelPopup = NSPopUpButton()
    private let argsField = NSTextField()
    private let loginCheckbox = NSButton(checkboxWithTitle: "Start ClaudeVoice at login",
                                         target: nil, action: nil)
    private let downloadStatus = NSTextField(labelWithString: "")

    private static let modelDownloads: [(title: String, file: String)] = [
        ("Download English model (142 MB)", "ggml-base.en.bin"),
        ("Download multilingual model (148 MB) — auto-detects language", "ggml-base.bin"),
    ]

    func show() {
        if window == nil { build() }
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: Layout

    private func build() {
        let grid = NSGridView()
        grid.rowSpacing = 12
        grid.columnSpacing = 10

        keyPopup.target = self
        keyPopup.action = #selector(keyChanged)
        voicePopup.target = self
        voicePopup.action = #selector(voiceChanged)
        modelPopup.target = self
        modelPopup.action = #selector(modelChanged)
        argsField.placeholderString = "e.g. --permission-mode acceptEdits"
        argsField.target = self
        argsField.action = #selector(argsChanged)
        loginCheckbox.target = self
        loginCheckbox.action = #selector(loginToggled)

        grid.addRow(with: [label("Push-to-talk key:"), keyPopup])
        grid.addRow(with: [label("Voice:"), voicePopup])
        grid.addRow(with: [label("Whisper model:"), modelPopup])

        let downloadStack = NSStackView()
        downloadStack.orientation = .vertical
        downloadStack.alignment = .leading
        downloadStack.spacing = 6
        for (index, dl) in Self.modelDownloads.enumerated() {
            let b = NSButton(title: dl.title, target: self, action: #selector(downloadModel(_:)))
            b.tag = index
            b.bezelStyle = .rounded
            downloadStack.addArrangedSubview(b)
        }
        downloadStatus.textColor = .secondaryLabelColor
        downloadStack.addArrangedSubview(downloadStatus)
        grid.addRow(with: [label(""), downloadStack])

        grid.addRow(with: [label("Claude CLI args:"), argsField])
        grid.addRow(with: [label(""), loginCheckbox])

        argsField.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
        for popup in [keyPopup, voicePopup, modelPopup] {
            popup.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
        }

        let content = NSView()
        grid.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            grid.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
        ])

        let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable],
                         backing: .buffered, defer: false)
        w.title = "ClaudeVoice Preferences"
        w.sharingType = .none // never visible in a screen share
        w.contentView = content
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.setContentSize(NSSize(width: 480, height: 300))
        w.center()
        window = w
    }

    private func label(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.alignment = .right
        return l
    }

    // MARK: State

    private func refresh() {
        keyPopup.removeAllItems()
        for opt in Config.pttOptions { keyPopup.addItem(withTitle: opt.name) }
        keyPopup.selectItem(at: Config.pttIndex)

        voicePopup.removeAllItems()
        voicePopup.addItem(withTitle: "Natural · George, British (default)")
        voicePopup.lastItem?.representedObject = ""
        for v in NeuralVoice.voices.dropFirst() {
            voicePopup.addItem(withTitle: "Natural · \(v.label)")
            voicePopup.lastItem?.representedObject = "kokoro:" + v.id
        }
        voicePopup.menu?.addItem(.separator())
        let voices = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") || $0.language.hasPrefix("pt") }
            .sorted { $0.name < $1.name }
        for v in voices {
            let quality = v.quality == .premium ? " · premium"
                : v.quality == .enhanced ? " · enhanced" : ""
            voicePopup.addItem(withTitle: "\(v.name) (\(v.language))\(quality)")
            voicePopup.lastItem?.representedObject = v.identifier
        }
        if !Config.voiceId.isEmpty,
           let idx = voicePopup.itemArray.firstIndex(where: {
               $0.representedObject as? String == Config.voiceId
           }) {
            voicePopup.selectItem(at: idx)
        }

        refreshModels()
        argsField.stringValue = Config.claudeArgsString
        loginCheckbox.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    private func refreshModels() {
        modelPopup.removeAllItems()
        let dir = Config.modelsDir
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
            .filter { $0.hasSuffix(".bin") }.sorted()
        var paths = files.map { dir + "/" + $0 }
        if !paths.contains(Config.whisperModel) { paths.append(Config.whisperModel) }
        for path in paths {
            let name = (path as NSString).lastPathComponent
            let exists = FileManager.default.fileExists(atPath: path)
            modelPopup.addItem(withTitle: exists ? name : name + " (missing)")
            modelPopup.lastItem?.representedObject = path
        }
        if let idx = modelPopup.itemArray.firstIndex(where: {
            $0.representedObject as? String == Config.whisperModel
        }) {
            modelPopup.selectItem(at: idx)
        }
    }

    // MARK: Actions

    @objc private func keyChanged() { Config.pttIndex = keyPopup.indexOfSelectedItem }

    @objc private func voiceChanged() {
        Config.voiceId = voicePopup.selectedItem?.representedObject as? String ?? ""
    }

    @objc private func modelChanged() {
        if let path = modelPopup.selectedItem?.representedObject as? String {
            Config.whisperModel = path
        }
    }

    @objc private func argsChanged() { Config.claudeArgsString = argsField.stringValue }

    func windowWillClose(_ notification: Notification) {
        Config.claudeArgsString = argsField.stringValue
    }

    @objc private func loginToggled() {
        do {
            if loginCheckbox.state == .on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            downloadStatus.stringValue = "Login item: \(error.localizedDescription)"
        }
        loginCheckbox.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func downloadModel(_ sender: NSButton) {
        let file = Self.modelDownloads[sender.tag].file
        let dest = Config.modelsDir + "/" + file
        guard !FileManager.default.fileExists(atPath: dest) else {
            downloadStatus.stringValue = "\(file) already downloaded."
            Config.whisperModel = dest
            refreshModels()
            return
        }
        guard let url = URL(string:
            "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(file)") else { return }
        sender.isEnabled = false
        downloadStatus.stringValue = "Downloading \(file)…"
        let task = URLSession.shared.downloadTask(with: url) { tmp, _, error in
            DispatchQueue.main.async {
                sender.isEnabled = true
                if let tmp, error == nil {
                    try? FileManager.default.createDirectory(
                        atPath: Config.modelsDir, withIntermediateDirectories: true)
                    try? FileManager.default.removeItem(atPath: dest)
                    do {
                        try FileManager.default.moveItem(at: tmp, to: URL(fileURLWithPath: dest))
                        Config.whisperModel = dest
                        self.downloadStatus.stringValue = "\(file) ready."
                        self.refreshModels()
                    } catch {
                        self.downloadStatus.stringValue = "Save failed: \(error.localizedDescription)"
                    }
                } else {
                    self.downloadStatus.stringValue =
                        "Download failed: \(error?.localizedDescription ?? "unknown error")"
                }
            }
        }
        task.resume()
    }
}
