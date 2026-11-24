// Energy — what Jarvis costs while it waits (plans/next-level.md §8, "Idle is free"). Counts model loads,
// reads this process's CPU time and wakeups from the kernel, and shows them against the budget in
// Settings → Files & Data. Nothing here polls: numbers are read when the section appears, plus one
// 10-second sample you start by opening it.

import AVFoundation
import SwiftUI
import Darwin

enum Energy {
    // MARK: Model loads (today)
    private static let d = UserDefaults.standard
    private static func key(_ k: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return "energy.\(f.string(from: Date())).\(k)"
    }
    /// Call where a model process starts ("whisper", "brain").
    static func loaded(_ model: String) { d.set(d.integer(forKey: key("load.\(model)")) + 1, forKey: key("load.\(model)")) }
    static func loadsToday(_ model: String) -> Int { d.integer(forKey: key("load.\(model)")) }

    // MARK: This process, from the kernel

    struct Sample { let at: Date; let cpu: Double; let wakeups: UInt64; let alive: Double }   // seconds

    static func sample() -> Sample? {
        var info = rusage_info_v2()
        let ok = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V2, $0) }
        }
        guard ok == 0 else { return nil }
        var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
        let toSecs = { (ticks: UInt64) in Double(ticks) * Double(tb.numer) / Double(tb.denom) / 1e9 }
        return Sample(at: Date(), cpu: toSecs(info.ri_user_time + info.ri_system_time),
                      wakeups: info.ri_pkg_idle_wkups + info.ri_interrupt_wkups,
                      alive: toSecs(mach_absolute_time() - info.ri_proc_start_abstime))
    }
}

/// Settings → Files & Data → "Energy today".
struct EnergySection: View {
    @State private var window: (cpu: Double, wakeups: Double)?
    @State private var measuring = false

    var body: some View {
        let spend = Spend.today
        Section {
            row("Speech-to-text loads", "\(Energy.loadsToday("whisper"))", budget: "≤ 1 a day", ok: Energy.loadsToday("whisper") <= 1)
            row("On-device model loads", "\(Energy.loadsToday("brain"))", budget: "only when needed", ok: Energy.loadsToday("brain") <= 3)
            row("Speech dropped without a reply", "\(Gate.droppedToday)", budget: "noise, other voices, fragments", ok: nil)
            row("Claude turns", "\(spend.claudeTurns) · " + String(format: "$%.2f", spend.claude), budget: "\(spend.skipped) answered without Claude", ok: nil)
            if let s = Energy.sample(), s.alive > 60 {
                row("CPU since launch", String(format: "%.2f%% · %.1f wakeups/s", s.cpu / s.alive * 100, Double(s.wakeups) / s.alive),
                    budget: "average, talking included; at rest the aim is < 0.5% and ≤ 1/s", ok: nil)
            }
            if AudioCore.shared.echoCancelling {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Mic mode")
                        Text(AudioCore.voiceIsolation
                             ? "Voice Isolation keeps Apple's noise model running all day (about a fifth of a core). With Standard, Jarvis pauses it while it's quiet."
                             : "Standard: echo cancelling runs only while Jarvis is talking.")
                            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Text(AudioCore.voiceIsolation ? "Voice Isolation" : "Standard")
                        .foregroundStyle(AudioCore.voiceIsolation ? Color.orange : Color.primary)
                    Button("Change…") { AVCaptureDevice.showSystemUserInterface(.microphoneModes) }
                        .help("Opens macOS's Mic Mode picker for Jarvis. Jarvis can't change it itself.")
                }
            }
            HStack {
                Text("Last 10 seconds")
                Spacer()
                if let w = window {
                    Text(String(format: "%.2f%% CPU · %.1f wakeups/s", w.cpu, w.wakeups)).monospacedDigit()
                        .foregroundStyle(w.cpu < 0.5 && w.wakeups <= 1 ? Color.secondary : Color.orange)
                } else if measuring {
                    ProgressView().controlSize(.small)
                }
                Button(measuring ? "Measuring…" : "Measure") { measure() }.disabled(measuring)
            }
            .help("Includes drawing this window, so the number at rest is lower. Close Settings and use Activity Monitor for the true idle figure.")
        } header: {
            Text("Energy today")
        } footer: {
            Text("Jarvis aims to cost almost nothing while it waits: no polling with the notch closed, models loaded once and kept warm, and no answer to speech that wasn't meant for it.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ title: String, _ value: String, budget: String, ok: Bool?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(budget).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(ok == false ? Color.orange : Color.primary)
        }
        .accessibilityElement(children: .combine)
    }

    private func measure() {
        guard let a = Energy.sample() else { return }
        measuring = true; window = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            measuring = false
            guard let b = Energy.sample() else { return }
            let span = b.at.timeIntervalSince(a.at)
            window = ((b.cpu - a.cpu) / span * 100, Double(b.wakeups - a.wakeups) / span)
        }
    }
}
