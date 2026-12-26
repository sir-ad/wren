// wren-act: Wren's fast local hands for any Mac app, from the command line (Claude, wren-run).
// Compiled together with Sources/Wren/AppHands.swift by bin/wren-act; see that file for how it works.

import AppKit

let usage = """
wren-act: operate any Mac app in one local call (menus, buttons, fields, tabs, windows, Settings panes).

  wren-act "<request>" [--app NAME]      do it: "new note" --app Notes, "export as PDF in Safari",
                                           "switch to the Inbox tab", "type \\"hello\\" into search",
                                           "open Bluetooth settings", "press cmd+shift+n", "open report.pdf in Preview"
  wren-act menu "<item | Menu > Item>" [--app NAME]    a menu command (fuzzy title, or an exact path)
  wren-act click "<label>" [--app NAME] [--role button|tab|field|row|link|checkbox]
  wren-act type "<text>" [--into "<field>"] [--submit] [--app NAME]   (--submit: Return, search fields only)
  wren-act keys "<cmd+shift+n>" [--app NAME]
  wren-act window "<title words>" [--app NAME]
  wren-act settings "<pane>"             e.g. bluetooth, sound, displays, wi-fi, keyboard, notifications
  wren-act open "<file, folder or ~/path>" [--app NAME]
  wren-act draft-mail --to ADDRESS [--subject S] [--body B]     a visible Mail draft; never sends
  wren-act ui [--app NAME] [--grep WORDS] [--no-menus]  what's on screen as text: the front window's
                                           controls and the app's menu commands (no screenshot, ~0.1–0.5 s)
  wren-act menus [--app NAME] [--grep WORDS]            just the menu commands (cached per app version)

  --json        one JSON line: ok, line, route, did, candidates, ms
  --allow-share act even during a screen share (only when the user asked for it)

Prints one short line (what was done, or why not, with close matches). Exit 0 done, 1 not done, 2 usage.
Never sends, deletes, pays, posts, shares or quits; never types passwords or codes; Return only in search fields.
"""

var args = Array(CommandLine.arguments.dropFirst())
func flag(_ name: String) -> Bool {
    if let i = args.firstIndex(of: name) { args.remove(at: i); return true }
    return false
}
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
}

if args.isEmpty || ["-h", "--help", "help"].contains(args[0]) { print(usage); exit(args.isEmpty ? 2 : 0) }
AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)
guard AXIsProcessTrusted() else {
    print("I don't have Accessibility access here. Run me from Wren (it has it), or grant it in Privacy & Security.")
    exit(1)
}

let asJSON = flag("--json")
let allowShare = flag("--allow-share")
let submit = flag("--submit")
let noMenus = flag("--no-menus")
let appName = option("--app")
let role = option("--role")
let into = option("--into")
let grep = option("--grep")
let to = option("--to"), subject = option("--subject"), body = option("--body")

func finish(_ o: AppHands.Outcome) -> Never {
    if asJSON { print(o.json) } else {
        var line = o.did.isEmpty || !o.ok ? o.line : "Done: \(o.did)."
        if !o.ok, !o.did.isEmpty { line += " (\(o.did))" }
        if !o.candidates.isEmpty { line += "\nClosest: " + o.candidates.joined(separator: " | ") }
        print(line)
    }
    exit(o.ok ? 0 : 1)
}

/// The named app (launched and brought forward to act on it; only launched to read it), else the front app.
func target(read: Bool = false) -> NSRunningApplication {
    if let n = appName {
        guard let ref = AppHands.findApp(n) else { print("I couldn't find an app called \(n)."); exit(1) }
        if read, let r = AppHands.runningApp(ref) { return r }
        guard let r = AppHands.bringForward(ref) else { print("I couldn't open \(n)."); exit(1) }
        return r
    }
    guard let r = AppHands.frontApp() else { print("I can't tell which app is in front."); exit(1) }
    return r
}

func guarded() {
    if AppHands.screenLocked() { finish(AppHands.Outcome(ok: false, line: "Your Mac is locked.", route: "refused")) }
    if !allowShare, AppHands.sharingActive() {
        finish(AppHands.Outcome(ok: false, line: "You're sharing your screen, so I'm not touching anything. Say so if you want me to.", route: "refused"))
    }
}

func guardTarget(_ app: NSRunningApplication) {
    let bid = app.bundleIdentifier ?? ""
    if AppHands.sensitiveBundles.contains(where: { bid.hasPrefix($0) }) {
        finish(AppHands.Outcome(ok: false, line: "That's a password manager. I won't touch it.", route: "refused"))
    }
    if bid == "io.github.sir-ad.wren" {
        finish(AppHands.Outcome(ok: false, line: "I won't operate my own window.", route: "refused"))
    }
}

func timed(_ f: () -> AppHands.Outcome) -> AppHands.Outcome {
    let t0 = Date()
    var o = f()
    o.ms = Int(Date().timeIntervalSince(t0) * 1000)
    AppHands.log("cli \(o.route) \(o.ok ? "ok" : "no"): \(o.did.isEmpty ? o.line : o.did) (\(o.ms) ms)")
    return o
}

let cmd = args.first!
let rest = args.dropFirst().joined(separator: " ")
switch cmd {
case "ui", "see":
    print(AppHands.describe(app: target(read: true), menus: !noMenus, grep: grep))
case "menus":
    let app = target(read: true)
    let items = AppHands.menuItems(app).items.filter { it in grep.map { AppHands.pretty(it).lowercased().contains($0.lowercased()) } ?? true }
    print(items.map(AppHands.pretty).joined(separator: "\n"))
case "voice":   // how the voice app would route a spoken phrase (nothing is run)
    print(AppHands.voiceAction(rest).map { $0.joined(separator: " | ").replacingOccurrences(of: "\u{1F}", with: " ▸ ") } ?? "nil (not an in-app command)")
case "match":   // which menu command a request would press, without pressing it
    let app = target(read: true)
    let items = AppHands.menuItems(app).items
    print("best:", AppHands.bestMenu(rest, items, voice: false).map(AppHands.pretty) ?? "none (ambiguous or below the bar)",
          "| voice:", AppHands.bestMenu(rest, items, voice: true).map(AppHands.pretty) ?? "none")
    for (it, sc) in AppHands.rankMenu(rest, items).prefix(4) { print(String(format: "  %.2f  %@", sc, AppHands.pretty(it))) }
case "menu":
    guarded()
    let app = target(); guardTarget(app)
    finish(timed { AppHands.runMenu(rest, app: app, voice: false) })
case "click", "press":
    guarded()
    let app = target(); guardTarget(app)
    finish(timed { AppHands.pressControl(rest, app: app, role: role) })
case "type":
    guarded()
    let app = target(); guardTarget(app)
    finish(timed { AppHands.typeText(rest, into: into, app: app, submit: submit) })
case "keys", "key":
    guarded()
    let app = target(); guardTarget(app)
    finish(timed { AppHands.pressKeys(rest, app: app) })
case "window":
    guarded()
    let app: NSRunningApplication? = appName == nil ? nil : target()
    if let app { guardTarget(app) }
    finish(timed { AppHands.switchWindow(rest, app: app) })
case "settings":
    guarded()
    let pane = AppHands.settingsPane(in: AppHands.full(rest) + " settings") ?? AppHands.full(rest)
    finish(timed { AppHands.openSettings(pane) })
case "open":
    guarded()
    guard let url = AppHands.resolveFile(rest) else {
        finish(timed { AppHands.perform("open " + rest, AppHands.Options(app: appName, allowShare: allowShare)) })
    }
    finish(timed { AppHands.openFile(url, app: appName, reveal: false) })
case "draft-mail":
    guarded()
    guard let to else { print("draft-mail needs --to ADDRESS"); exit(2) }
    finish(timed { AppHands.mailDraft(to: to, subject: subject ?? "", body: body ?? "") })
case "do":
    finish(AppHands.perform(rest, AppHands.Options(app: appName, allowShare: allowShare, role: role, submit: submit)))
default:
    finish(AppHands.perform(args.joined(separator: " "), AppHands.Options(app: appName, allowShare: allowShare, role: role, submit: submit)))
}
