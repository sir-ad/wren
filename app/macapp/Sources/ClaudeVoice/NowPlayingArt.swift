// NowPlayingArt — the album cover for the music wing (`NowPlaying.artwork`) and its dominant colour.
//
// Event-driven, once per track: the Music / Spotify notification gives no picture, so on a track change we ask the
// player itself (osascript, off the main thread, only if that app is running): Spotify hands over an artwork URL
// (fetched once, https only); Music writes the cover's bytes to a temp file. The result is cached in memory by
// track, so replays and the next notification cost nothing. MediaRemote would be the other source, but macOS
// 15.4+ refuses it to third-party apps, so it is not used. No artwork (a stream, a denied permission): the wing
// keeps its tile.

import AppKit
import SwiftUI

struct NowPlayingArt {
    var image: NSImage
    var dominant: Color
}

enum NowPlayingArtwork {
    private static var cache: [String: NowPlayingArt] = [:]
    private static var order: [String] = []
    private static let limit = 24
    private static let queue = DispatchQueue(label: "jarvis.nowplaying.art", qos: .utility)

    /// The cache key for a track.
    static func key(app: String, title: String, artist: String, album: String) -> String { "\(app)|\(title)|\(artist)|\(album)" }

    static func cached(_ key: String) -> NowPlayingArt? { cache[key] }

    private static func store(_ key: String, _ art: NowPlayingArt) {
        if cache[key] == nil { order.append(key) }
        cache[key] = art
        while order.count > limit { cache[order.removeFirst()] = nil }
    }

    /// Fetch the cover for the track now playing in `app` and call `done` on the main thread (never with nil).
    static func fetch(app: String, key: String, done: @escaping (NowPlayingArt) -> Void) {
        queue.async {
            let image: NSImage?
            switch app {
            case "Spotify": image = spotify()
            case "Music": image = music()
            default: image = nil
            }
            guard let image else { return }
            let art = NowPlayingArt(image: image, dominant: dominantColor(of: image))
            DispatchQueue.main.async { store(key, art); done(art) }
        }
    }

    private static func running(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    private static func spotify() -> NSImage? {
        guard running("com.spotify.client") else { return nil }
        let r = runProcess("/usr/bin/osascript", ["-e", "tell application \"Spotify\" to get artwork url of current track"], timeout: 6)
        let s = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard r.code == 0, let url = URL(string: s), url.scheme == "https", let data = try? Data(contentsOf: url) else { return nil }
        return NSImage(data: data)
    }

    private static func music() -> NSImage? {
        guard running("com.apple.Music") else { return nil }
        let path = NSTemporaryDirectory() + "jarvis-art-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let script = """
        tell application "Music"
            if (count of artworks of current track) is 0 then return "none"
            set d to data of artwork 1 of current track
        end tell
        set f to open for access POSIX file "\(path)" with write permission
        set eof f to 0
        write d to f
        close access f
        return "ok"
        """
        let r = runProcess("/usr/bin/osascript", ["-e", script], timeout: 8)
        guard r.code == 0, r.out.hasPrefix("ok"), let data = FileManager.default.contents(atPath: path) else { return nil }
        return NSImage(data: data)
    }

    /// The cover's colour: a saturation-weighted average over an 8 × 8 sample, lifted so it still glows on black.
    static func dominantColor(of image: NSImage) -> Color {
        let n = 8
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let px = { ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n)); return ctx.data }()
        else { return IslandColor.thinking }
        let p = px.bindMemory(to: UInt8.self, capacity: n * n * 4)
        var r = 0.0, g = 0.0, b = 0.0, w = 0.0
        for i in 0..<(n * n) {
            let c = NSColor(srgbRed: Double(p[i * 4]) / 255, green: Double(p[i * 4 + 1]) / 255, blue: Double(p[i * 4 + 2]) / 255, alpha: 1)
            let weight = 0.05 + Double(c.saturationComponent) * Double(c.brightnessComponent)   // grey and near-black pixels barely count
            r += Double(c.redComponent) * weight; g += Double(c.greenComponent) * weight; b += Double(c.blueComponent) * weight; w += weight
        }
        guard w > 0 else { return IslandColor.thinking }
        let avg = NSColor(srgbRed: r / w, green: g / w, blue: b / w, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0
        avg.usingColorSpace(.deviceRGB)?.getHue(&h, saturation: &s, brightness: &v, alpha: nil)
        return Color(hue: Double(h), saturation: Double(max(s, 0.35)), brightness: Double(max(v, 0.7)))
    }
}
