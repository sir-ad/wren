// MenuGroups: the menu-bar menu in four parts (Phase 3, step 6; decision: hide, don't delete).
//
//   status (what Wren is doing, what it heard and said)
//   Wren:   Copy Last Reply, Stop Speaking, New Conversation, Open the Room, Show Muse, Teleprompter, Settings…
//   Quiet:  Stop listening for 1 hour, the wake word, Hide notch, the kill switch, and the meeting/screen lines
//           that only show when they apply
//   Help ▸  Welcome, permissions, accessibility, voice training, screen-share check, the intro
//   More ▸  everything else, in the named groups it had (Voice, Dictation, Ambient, Meetings, Autonomy & checks,
//           Lock screen, Setup): toggles that are also in Settings, and the rare ones
//   Quit
// Items are matched by the start of their title, so `buildMenu` keeps creating them in one flat list; an item no rule
// names lands at the top of More (never lost). Nothing is removed.

import AppKit

enum MenuGroups {
    static let wren = ["Copy Last Reply", "Stop Speaking", "New Conversation", "Open the Room", "Show Muse",
                       "Teleprompter: Show", "Settings…"]
    static let quiet = ["Stop listening", "Listen for", "Hide notch", "Kill switch", "Turn Wren back on"]
    static let help = ["Welcome to Wren", "Set Up Permissions", "Fix Accessibility", "Train My Voice", "Retrain My Voice",
                       "Check Screen-Share", "Replay intro"]
    static let more: [(title: String, symbol: String, prefixes: [String])] = [
        ("Voice", "waveform", ["Notch Sensitivity", "Keep listening", "Echo cancellation", "Forget My Voice", "Smarter answers"]),
        ("Dictation", "keyboard", ["Dictation", "Open Keyboard Settings", "Polish dictation", "Paste Last Dictation", "Edit Vocabulary"]),
        ("Ambient", "sparkles", ["Muse", "Writing assist", "Edge glow", "Spoken morning briefing"]),
        ("Meetings", "person.3", ["Live meeting intelligence", "Join Teams", "Auto-record calls", "Meeting:",
                                  "Speak replies during meetings", "Allow Call Audio", "Teleprompter: Edit"]),
        ("Autonomy & checks", "bolt.shield", ["Act without asking", "Fact-check with Jev"]),
        ("Lock screen", "lock.display", ["Use Wren Glow", "Preview Wren Glow"]),
        ("Setup", "gearshape", ["Project:", "Claude project"]),
    ]

    /// `status`: the lines at the top. `contextual`: hidden lines that show only when they apply (they go in Quiet).
    /// `setup`: items that belong in More ▸ Setup whatever their title says.
    static func arrange(_ flat: NSMenu, status: [NSMenuItem], contextual: [NSMenuItem], setup: [NSMenuItem]) -> NSMenu {
        let items = flat.items.filter { !$0.isSeparatorItem }
        flat.removeAllItems()
        let quit = items.first { $0.action == #selector(NSApplication.terminate(_:)) }
        func starts(_ item: NSMenuItem, _ prefixes: [String]) -> Bool { prefixes.contains { item.title.hasPrefix($0) } }
        func ordered(_ prefixes: [String]) -> [NSMenuItem] {
            prefixes.flatMap { p in items.filter { $0.title.hasPrefix(p) && !status.contains($0) && !contextual.contains($0) } }
        }

        let top = ordered(wren), quietItems = ordered(quiet), helpItems = ordered(help)
        let placed = Set((status + contextual + top + quietItems + helpItems + [quit].compactMap { $0 }).map(ObjectIdentifier.init))
        var groups: [String: [NSMenuItem]] = [:]
        var loose: [NSMenuItem] = []
        for item in items where !placed.contains(ObjectIdentifier(item)) {
            if setup.contains(item) { groups["Setup", default: []].append(item); continue }
            if let g = more.first(where: { starts(item, $0.prefixes) }) { groups[g.title, default: []].append(item) }
            else { loose.append(item) }
        }

        let out = NSMenu()
        status.forEach { out.addItem($0) }
        out.addItem(.separator())
        out.addItem(.sectionHeader(title: "Wren"))
        top.forEach { out.addItem($0) }
        out.addItem(.separator())
        out.addItem(.sectionHeader(title: "Quiet"))
        (quietItems + contextual).forEach { out.addItem($0) }
        out.addItem(.separator())
        out.addItem(submenu("Help", "questionmark.circle", helpItems))
        let moreMenu = NSMenu()
        loose.forEach { moreMenu.addItem($0) }
        if !loose.isEmpty { moreMenu.addItem(.separator()) }
        for g in more { if let its = groups[g.title], !its.isEmpty { moreMenu.addItem(submenu(g.title, g.symbol, its)) } }
        let moreItem = NSMenuItem(title: "More", action: nil, keyEquivalent: "")
        moreItem.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
        moreItem.submenu = moreMenu
        out.addItem(moreItem)
        out.addItem(.separator())
        if let quit { out.addItem(quit) }
        return out
    }

    private static func submenu(_ title: String, _ symbol: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let m = NSMenu()
        items.forEach { m.addItem($0) }
        let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        it.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        it.submenu = m
        return it
    }

}
