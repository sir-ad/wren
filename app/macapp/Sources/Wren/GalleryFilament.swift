// GalleryFilament: the filament (Filament.swift) in every mode, at true size on black, at three levels, still
// (Reduce Motion), and as the left ear of the closed island. Live modes are drawn with a frozen clock so the render
// is the same every time.

import SwiftUI

@objc(WrenGalleryFilament)
final class GalleryFilament: NSObject, GalleryProvider {
    var galleryTitle: String { "Filament: the one mark, every mode" }

    /// Room around the mark for its glow and for the tile's title.
    private static let cell = CGSize(width: 190, height: 40)
    /// The closed island's left ear.
    private static let ear = CGSize(width: 265, height: 32)
    private static let earRadius: CGFloat = 12
    private static let earInset: CGFloat = 14
    private static let earMargin: CGFloat = 6

    private static let modes: [(String, FilamentMode)] = [
        ("Rest", .rest), ("Armed", .armed), ("Listening", .listening), ("Thinking", .thinking),
        ("Speaking", .speaking), ("Done", .done), ("Attention", .attention),
    ]

    @MainActor private func tile(_ title: String, _ mark: Filament) -> GalleryTile {
        GalleryTile(title, size: Self.cell) {
            mark.frame(width: Self.cell.width, height: Self.cell.height).background(Color.black)
        }
    }

    @MainActor func galleryTiles() -> [GalleryTile] {
        var tiles: [GalleryTile] = Self.modes.map { name, mode in
            tile(name, Filament(mode: mode, level: 0.5, clock: 0.55))
        }
        for level in [0.1, 0.5, 0.9] {
            tiles.append(tile("Listening, level \(level)", Filament(mode: .listening, level: level, clock: 0.3)))
        }
        for level in [0.1, 0.5, 0.9] {
            tiles.append(tile("Speaking, level \(level)", Filament(mode: .speaking, level: level, clock: 0.3)))
        }
        for (i, t) in [0.55, 0.8, 1.05].enumerated() {
            tiles.append(tile("Thinking, swell \(i + 1) of 3", Filament(mode: .thinking, clock: t)))
        }
        tiles.append(tile("Thinking after 60 s: still", Filament(mode: .thinking, still: true)))
        for (name, mode) in Self.modes where mode != .rest {
            tiles.append(tile("Reduce Motion: \(name)", Filament(mode: mode, still: true)))
        }
        for (name, mode) in Self.modes {
            // A faint backdrop behind the pill, so its black edge shows against the gallery's black.
            let room = CGSize(width: Self.ear.width + 2 * Self.earMargin, height: Self.ear.height + 2 * Self.earMargin)
            tiles.append(GalleryTile("Left ear: \(name)", size: room) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: Self.earRadius, style: .continuous).fill(Color.black)
                    Filament(mode: mode, level: 0.5, clock: 0.55).padding(.leading, Self.earInset)
                }
                .frame(width: Self.ear.width, height: Self.ear.height)
                .frame(width: room.width, height: room.height)
                .background(IslandMetrics.fill2)
            })
        }
        return tiles
    }
}
