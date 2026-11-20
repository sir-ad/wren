// AudioCore — one audio engine for Jarvis's ears AND voice, so it can listen while it talks.
//
// v1 had two engines: the microphone (Listener) and the voice (VoiceFX). The mic heard Jarvis's own
// voice, so the only safe way to interrupt was "Hey Jarvis" or the key. Now the voice plays through
// the same engine whose input has Apple's voice processing on (acoustic echo cancellation, noise
// suppression, AGC): macOS subtracts what Jarvis is saying from what the mic hears, so you can just
// start talking over it.
//
// Echo cancellation is only switched on when the sound comes out of the speakers. On headphones
// (wired, AirPods) nothing leaks back, and voice processing would only cost quality — and with
// AirPods, force the low-quality call profile.
//
// When the mic is released (calls, shares, dictation, wake word off) the engine is rebuilt without an
// input, so the orange mic indicator really goes away and the voice still works.

import AVFoundation
import CoreAudio
import Foundation

final class AudioCore {
    static let shared = AudioCore()

    private(set) var engine = AVAudioEngine()
    private(set) var micOn = false
    private(set) var echoCancelling = false
    /// Mic buffers (any format; channel 0 is the processed voice).
    private var micTap: ((AVAudioPCMBuffer) -> Void)?
    /// Playback nodes living on the engine (VoiceFX). Moved across rebuilds.
    private var clients: [AudioCoreClient] = []
    /// Called when a rebuild cut off speech that was playing (the Speaker resets its queue).
    var onPlaybackInterrupted: (() -> Void)?
    private var configObserver: NSObjectProtocol?
    private var routeListenerInstalled = false
    private var rebuilding = false
    private var lastRebuild = Date.distantPast
    private var recentRebuilds: [Date] = []

    static var echoCancelEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "echoCancel") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "echoCancel") }
    }

    /// True when talking over Jarvis can't be confused with Jarvis itself: echo-cancelled, or on headphones.
    var echoSafe: Bool { echoCancelling || Self.outputIsPrivate() }

    private init() {
        watchConfiguration()
    }

    func register(_ c: AudioCoreClient) {
        clients.append(c)
        c.attach(to: engine)
    }

    // MARK: Microphone

    func startMic(tap: @escaping (AVAudioPCMBuffer) -> Void) {
        micTap = tap
        rebuild(mic: true)
    }

    func stopMic() {
        micTap = nil
        guard micOn else { return }
        rebuild(mic: false)
    }

    /// Re-evaluate the route (headphones in/out, echo-cancel setting changed).
    func refresh() {
        if micOn { rebuild(mic: true) }
    }

    private func rebuild(mic: Bool) {
        guard !rebuilding else { return }
        rebuilding = true
        defer { rebuilding = false }
        let old = engine
        let wasPlaying = clients.contains { $0.isPlaying }
        if micOn { old.inputNode.removeTap(onBus: 0) }
        old.stop()
        clients.forEach { $0.detach(from: old) }
        if let o = configObserver { NotificationCenter.default.removeObserver(o); configObserver = nil }

        let e = AVAudioEngine()
        engine = e
        echoCancelling = false
        micOn = false
        if mic, let tap = micTap {
            // Order matters: the output side must exist before voice processing is switched on, or
            // the voice-processing IO unit fails to initialise (-10875) on this hardware.
            _ = e.outputNode
            _ = e.mainMixerNode
            let input = e.inputNode
            let wantAEC = Self.echoCancelEnabled && !Self.outputIsPrivate()
            if wantAEC {
                do {
                    try input.setVoiceProcessingEnabled(true)
                    // Don't let voice processing push the user's music and calls down all day.
                    if #available(macOS 14.0, *) {
                        input.voiceProcessingOtherAudioDuckingConfiguration =
                            AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
                    }
                    echoCancelling = input.isVoiceProcessingEnabled
                } catch {
                    jarvisLog("audio: echo cancellation unavailable (\(error.localizedDescription))")
                }
            }
            let hw = input.outputFormat(forBus: 0)
            if hw.sampleRate > 0 {
                input.installTap(onBus: 0, bufferSize: 4096, format: hw) { buf, _ in tap(buf) }
                micOn = true
            } else {
                jarvisLog("audio: no input device")
            }
        }
        clients.forEach { $0.attach(to: e) }
        _ = e.mainMixerNode   // make sure output is wired before start
        if micOn {
            do {
                try e.start()
                jarvisLog("audio: mic on\(echoCancelling ? " · echo cancelling" : Self.outputIsPrivate() ? " · headphones" : " · speakers, no echo cancelling")")
            } catch {
                jarvisLog("audio: engine failed to start (\(error.localizedDescription)); retrying without echo cancelling")
                if echoCancelling {
                    e.inputNode.removeTap(onBus: 0)
                    try? e.inputNode.setVoiceProcessingEnabled(false)
                    echoCancelling = false
                    let hw = e.inputNode.outputFormat(forBus: 0)
                    if hw.sampleRate > 0, let tap = micTap { e.inputNode.installTap(onBus: 0, bufferSize: 4096, format: hw) { b, _ in tap(b) } }
                    micOn = (try? e.start()) != nil
                } else { micOn = false }
            }
        } else {
            jarvisLog("audio: mic released")
        }
        lastRebuild = Date()
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: .main) { [weak self] _ in
            guard let self, self.engine === e else { return }
            // Switching voice processing on can itself post a change: ignore those, and never loop.
            guard Date().timeIntervalSince(self.lastRebuild) > 2 else { return }
            self.recentRebuilds = self.recentRebuilds.filter { Date().timeIntervalSince($0) < 60 } + [Date()]
            guard self.recentRebuilds.count <= 4 else { jarvisLog("audio: too many device changes, holding the current setup"); return }
            jarvisLog("audio: device configuration changed, rebuilding")
            self.rebuild(mic: self.micTap != nil)
        }
        if wasPlaying { onPlaybackInterrupted?() }
    }

    // MARK: Route

    private func watchConfiguration() {
        guard !routeListenerInstalled else { return }
        routeListenerInstalled = true
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main) { [weak self] _, _ in
            self?.routeChanged()
        }
        // Headphones plugged into the built-in jack change the data source, not the device.
        if let dev = Self.defaultOutput() {
            var src = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource,
                                                 mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(dev, &src, DispatchQueue.main) { [weak self] _, _ in self?.routeChanged() }
        }
    }

    private var lastPrivate: Bool?
    private func routeChanged() {
        let p = Self.outputIsPrivate()
        guard p != lastPrivate else { return }
        lastPrivate = p
        jarvisLog("audio: output is now \(p ? "headphones" : "speakers")")
        if micOn { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.rebuild(mic: true) } }
    }

    static func defaultOutput() -> AudioDeviceID? {
        var dev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let st = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev)
        return st == noErr && dev != 0 ? dev : nil
    }

    /// Headphones of any kind: what Jarvis says can't reach the mic.
    static func outputIsPrivate() -> Bool {
        guard let dev = defaultOutput() else { return false }
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &transport) == noErr else { return false }
        if transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE { return true }
        if transport == kAudioDeviceTransportTypeBuiltIn {
            var src: UInt32 = 0
            var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource,
                                               mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            if AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &src) == noErr { return src == 0x6864_706E } // 'hdpn'
        }
        return false
    }
}

/// Something that plays through AudioCore's engine and moves with it when it's rebuilt.
protocol AudioCoreClient: AnyObject {
    func attach(to engine: AVAudioEngine)
    func detach(from engine: AVAudioEngine)
    var isPlaying: Bool { get }
}
