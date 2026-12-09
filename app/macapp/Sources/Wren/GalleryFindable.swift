// GalleryFindable: the "/" list, the local "What can you do?" answer and the empty Home's hint (Findable.swift).

import SwiftUI

@objc(WrenGalleryFindable)
final class GalleryFindable: NSObject, GalleryProvider {
    var galleryTitle: String { "Findable: every command, and what works here" }

    @MainActor func galleryTiles() -> [GalleryTile] {
        let safari = ContextActions.actions(for: ActionScene(bundle: "com.apple.Safari", appName: "Safari"))
        let tall = CGSize(width: GalleryFixtures.openSize.width, height: 520)
        func home(_ title: String, size: CGSize = tall, _ set: @escaping (NotchModel) -> Void) -> GalleryTile {
            GalleryFixtures.open(title, size: size, GalleryFixtures.inputs()) { m in m.contextActions = safari; set(m) }
        }
        return [
            home("\"/\" in Safari: its questions first, then every command") { $0.askText = "/" },
            home("\"/vol\": filtered as you type") { $0.askText = "/vol" },
            home("\"/time\": instant answers too") { $0.askText = "/time" },
            home("\"/xyzzy\": nothing matches") { $0.askText = "/xyzzy" },
            GalleryFixtures.open("What can you do? (in Safari, answered on the Mac)", size: CGSize(width: tall.width, height: 620),
                                 GalleryFixtures.inputs()) { m in
                m.hovering = false; m.contextActions = safari
                m.phase = .done; m.heard = "What can you do?"; m.answeredOnDevice = true
                m.reply = WrenCommands.help(app: "Safari", actions: safari).screen
            },
            home("Empty Home by day: \"/ Every command\" in the key row, no quote", size: GalleryFixtures.openSize) { $0.dayPhase = .day },
            home("Empty Home at night: the quote stays", size: GalleryFixtures.openSize) { $0.dayPhase = .night },
        ]
    }
}
