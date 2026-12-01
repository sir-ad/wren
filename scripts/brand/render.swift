// scripts/brand/render.swift — draws Wren's brand assets from code, so anyone can regenerate or adapt them.
//
//   swift scripts/brand/render.swift            → docs/brand/*.png and app/macapp/AppIcon.icns
//
// Colours are the app's own tokens (DESIGN.md → Colours): ion #6BD6FF, mint #73E69E, amber #FFBD4D, coral #FF6B5C,
// violet #B394FF on pure black. The mark is the thing you actually see: the notch, and Wren's orb glowing under it.
import AppKit
import SwiftUI

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
let out = root.appendingPathComponent("docs/brand")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

extension Color {
    init(hex: UInt32, _ a: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: a)
    }
}
enum Brand {
    static let ion = Color(hex: 0x6BD6FF), mint = Color(hex: 0x73E69E), amber = Color(hex: 0xFFBD4D)
    static let coral = Color(hex: 0xFF6B5C), violet = Color(hex: 0xB394FF)
    static let night = Color(hex: 0x0B1A22), ink = Color(hex: 0x000000)
}

/// The island: a black shape hanging from the top edge, square on top, round underneath.
struct Island: Shape {
    func path(in r: CGRect) -> Path {
        let rad = r.height * 0.5
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - rad))
        p.addArc(center: CGPoint(x: r.maxX - rad, y: r.maxY - rad), radius: rad, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: r.minX + rad, y: r.maxY))
        p.addArc(center: CGPoint(x: r.minX + rad, y: r.maxY - rad), radius: rad, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        p.closeSubpath()
        return p
    }
}

/// Wren's orb: a bright core, an ion body and a soft halo.
struct Orb: View {
    var size: CGFloat
    var tint: Color = Brand.ion
    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [tint.opacity(0.55), tint.opacity(0.12), .clear], center: .center,
                                         startRadius: size * 0.1, endRadius: size * 1.35))
                .frame(width: size * 2.8, height: size * 2.8)
            Circle().fill(RadialGradient(colors: [.white, tint, tint.opacity(0.35)], center: UnitPoint(x: 0.42, y: 0.38),
                                         startRadius: 0, endRadius: size * 0.55))
                .frame(width: size, height: size)
                .shadow(color: tint.opacity(0.9), radius: size * 0.25)
        }
    }
}

/// The mark: notch + orb on a dark tile (or nothing, `bare`).
struct Mark: View {
    var size: CGFloat
    var body: some View {
        ZStack(alignment: .top) {
            Orb(size: size * 0.34).frame(width: size, height: size).offset(y: size * 0.08)
            Island().fill(Color.black)
                .overlay(Island().stroke(Brand.ion.opacity(0.35), lineWidth: max(1, size * 0.006)))
                .frame(width: size * 0.48, height: size * 0.13)
        }
        .frame(width: size, height: size)
    }
}

/// macOS app icon: a squircle on the 1024 grid (824 pt body), night-to-black, the mark inside.
struct AppIcon: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: 0x12303D), Color(hex: 0x050B0F), .black], startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 185, style: .continuous).stroke(Color.white.opacity(0.10), lineWidth: 4))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.45), radius: 22, y: 12)
            ZStack(alignment: .top) {
                Orb(size: 250).frame(width: 824, height: 824).offset(y: 60)
                Island().fill(Color.black)
                    .overlay(Island().stroke(Brand.ion.opacity(0.4), lineWidth: 5))
                    .frame(width: 400, height: 104)
            }
            .frame(width: 824, height: 824)
            .clipShape(RoundedRectangle(cornerRadius: 185, style: .continuous))
        }
        .frame(width: 1024, height: 1024)
    }
}

struct Wordmark: View {
    var dark: Bool
    var size: CGFloat = 96
    var body: some View {
        HStack(spacing: size * 0.22) {
            Orb(size: size * 0.62).frame(width: size * 1.1, height: size * 1.1)
            Text("wren").font(.system(size: size, weight: .semibold, design: .rounded))
                .foregroundColor(dark ? .white : Color(hex: 0x0B0D10))
                .tracking(-size * 0.01)
        }
        .frame(width: size * 4.4, height: size * 1.8)
    }
}

struct Chip: View {
    var text: String, tint: Color
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(tint).frame(width: 10, height: 10)
            Text(text).font(.system(size: 22, weight: .medium, design: .rounded)).foregroundColor(.white.opacity(0.85))
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(Capsule().fill(Color.white.opacity(0.06)))
        .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
    }
}

/// 1280×640: the GitHub social preview and the README hero.
struct Banner: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black
            RadialGradient(colors: [Brand.ion.opacity(0.28), .clear], center: UnitPoint(x: 0.24, y: 0.55), startRadius: 0, endRadius: 520)
            // The notch, centred on the top edge, as on a MacBook.
            Island().fill(Color.black).overlay(Island().stroke(Color.white.opacity(0.10), lineWidth: 1.5))
                .frame(width: 300, height: 44).position(x: 640, y: 22)
            Orb(size: 150).position(x: 300, y: 335)
            VStack(alignment: .leading, spacing: 18) {
                Text("Wren").font(.system(size: 128, weight: .semibold, design: .rounded)).foregroundColor(.white)
                Text("A voice in your Mac's notch.").font(.system(size: 40, weight: .regular, design: .rounded))
                    .foregroundColor(.white.opacity(0.78))
                Text("Hold a key, ask out loud, hear the answer.").font(.system(size: 28, weight: .regular, design: .rounded))
                    .foregroundColor(.white.opacity(0.55))
                HStack(spacing: 12) {
                    Chip(text: "On-device speech", tint: Brand.mint)
                    Chip(text: "Claude Code", tint: Brand.ion)
                    Chip(text: "Open source", tint: Brand.amber)
                }
                .padding(.top, 14)
            }
            .position(x: 840, y: 330)
        }
        .frame(width: 1280, height: 640)
    }
}

struct Palette: View {
    let swatches: [(String, String, Color)] = [("Ion", "#6BD6FF", Brand.ion), ("Mint", "#73E69E", Brand.mint),
                                               ("Amber", "#FFBD4D", Brand.amber), ("Coral", "#FF6B5C", Brand.coral),
                                               ("Violet", "#B394FF", Brand.violet), ("Ink", "#000000", Brand.ink)]
    let meaning = ["Wren, thinking", "Done", "Needs you", "Listening, error", "Memory", "Every surface"]
    var body: some View {
        HStack(spacing: 18) {
            ForEach(Array(swatches.enumerated()), id: \.offset) { i, s in
                VStack(alignment: .leading, spacing: 10) {
                    RoundedRectangle(cornerRadius: 18).fill(s.2).frame(width: 170, height: 120)
                        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.15), lineWidth: 1))
                    Text(s.0).font(.system(size: 22, weight: .semibold, design: .rounded)).foregroundColor(.white)
                    Text(s.1).font(.system(size: 17, weight: .regular, design: .monospaced)).foregroundColor(.white.opacity(0.6))
                    Text(meaning[i]).font(.system(size: 16, weight: .regular, design: .rounded)).foregroundColor(.white.opacity(0.5))
                }
            }
        }
        .padding(36)
        .background(Color(hex: 0x0B0D10))
    }
}

@MainActor func save<V: View>(_ view: V, _ name: String, scale: CGFloat = 1, opaque: Bool = true) {
    let r = ImageRenderer(content: view)
    r.scale = scale
    r.isOpaque = opaque
    guard let cg = r.cgImage else { print("✗ \(name)"); return }
    let rep = NSBitmapImageRep(cgImage: cg)
    let url = out.appendingPathComponent(name)
    try? rep.representation(using: .png, properties: [:])?.write(to: url)
    print("✓ docs/brand/\(name)")
}

@MainActor func run() {
    save(AppIcon(), "wren-app-icon.png", opaque: false)
    save(Mark(size: 512).background(Color.clear), "wren-mark.png", opaque: false)
    save(Wordmark(dark: true).background(Color.black), "wren-lockup-dark.png", scale: 2)
    save(Wordmark(dark: false).background(Color.white), "wren-lockup-light.png", scale: 2)
    save(Wordmark(dark: true), "wren-lockup-on-dark-transparent.png", scale: 2, opaque: false)
    save(Wordmark(dark: false), "wren-lockup-on-light-transparent.png", scale: 2, opaque: false)
    save(Banner(), "wren-banner.png", scale: 1)
    save(Banner(), "wren-social-preview.png", scale: 1)
    save(Palette(), "wren-palette.png", scale: 2)

    // AppIcon.icns from the 1024 icon, with every size macOS asks for.
    let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("Wren.iconset")
    try? FileManager.default.removeItem(at: iconset)
    try? FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    for (base, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
        for s in scales {
            let r = ImageRenderer(content: AppIcon())
            r.scale = CGFloat(base * s) / 1024
            r.isOpaque = false
            guard let cg = r.cgImage else { continue }
            let name = s == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
            try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: iconset.appendingPathComponent(name))
        }
    }
    let icns = root.appendingPathComponent("app/macapp/AppIcon.icns")
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    p.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
    try? p.run(); p.waitUntilExit()
    print(p.terminationStatus == 0 ? "✓ app/macapp/AppIcon.icns" : "✗ AppIcon.icns (iconutil failed)")
}

MainActor.assumeIsolated { run() }
