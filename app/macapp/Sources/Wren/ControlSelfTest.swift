// `Wren --control-selftest`: the rules every way of controlling this Mac must pass, checked without touching the screen.
// The Mac's state (locked, sharing, kill switch…) is passed in, so the answers don't depend on this one.

import Foundation

enum ControlSelfTest {
    static func run() -> Int32 {
        var fails = 0
        func check(_ ok: Bool, _ what: String) {
            print("  \(ok ? "✓" : "✗") \(what)")
            if !ok { fails += 1 }
        }
        func verdict(_ op: String, label: String = "Next page", mode: ControlMode = .background, external: Bool = true,
                     _ now: SafetyGate.Conditions) -> String {
            SafetyGate.evaluate(SafetyRequest(op: op, targetLabel: label, text: "", bundleID: "com.example.app", url: "", mode: mode,
                                              isExternalMCP: external, isPasswordField: false, allowShare: false), now).name
        }
        let live = SafetyGate.Conditions(externalLive: true)
        check(verdict("click", live) == "allow", "a plain, named button may be pressed")
        check(verdict("click", label: "Delete", live) == "review", "a risky button waits for you")

        // The kill switch: nothing runs until Wren is back on.
        let off = SafetyGate.Conditions(killed: true, externalLive: true)
        for mode in [ControlMode.dryRun, .guide, .background, .drive] {
            check(verdict("click", mode: mode, off) == "deny", "kill switch: no click in \(mode.rawValue)")
        }
        check(verdict("click", external: false, off) == "deny", "kill switch: Wren's own actions stop too")
        check(verdict("screenshot", off) == "deny", "kill switch: no screenshot")
        for m in ["wren_look", "wren_query", "wren_screenshot", "wren_act", "wren_skill", "wren_context", "wren_present"] {
            check(ControlServer.shared.dispatch(method: m, params: [:], killed: true)["error"] != nil, "kill switch: \(m) is refused")
        }
        check(ControlServer.shared.dispatch(method: "wren_status", params: [:], killed: true)["error"] == nil, "kill switch: status still answers")

        // A button with no name can't be judged, so it isn't pressed.
        for label in ["", "  \n"] {
            check(verdict("click", label: label, live) == "review", "an unnamed button waits for you (\(label.count) blank characters)")
        }
        check(verdict("click", label: "", mode: .drive, live) == "review", "an unnamed button waits for you in drive mode")
        check(verdict("click", label: "", mode: .dryRun, live) == "allow", "a dry run may still name an unnamed button")
        check(WrenControl.label(title: "", description: nil, help: "Send message") == "Send message", "a tooltip names an icon button")
        check(WrenControl.label(title: "Save", description: "x", help: "y") == "Save", "the title comes first")
        check(WrenControl.label(title: " ", description: "", help: nil) == "", "nothing to go on is no name")

        // Another program may act only when you've turned that on in Settings, whatever it says about itself.
        let noLive = SafetyGate.Conditions()
        for mode in [ControlMode.background, .drive] {
            check(verdict("click", mode: mode, noLive) == "deny", "other apps can't act in \(mode.rawValue) until you allow it")
        }
        check(verdict("click", mode: .dryRun, noLive) == "allow", "other apps may always do a dry run")
        check(verdict("screenshot", noLive) == "allow", "a screenshot is a read, not an action")
        check(verdict("click", external: false, noLive) == "allow", "Wren's own actions don't need that setting")
        let s = WrenSettings.all.first { $0.key == SafetyGate.externalLiveKey }
        check(s?.defaultValue == .bool(false) && s?.guardLevel == .locked, "that setting is off to begin with, and only you can turn it on")

        print(fails == 0 ? "✓ all control checks passed" : "✗ \(fails) control check(s) failed")
        return fails == 0 ? 0 : 1
    }
}
