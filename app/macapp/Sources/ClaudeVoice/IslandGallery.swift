// IslandGallery — a normal, capturable window that renders every island component in every state
// (plans/v7-overhaul.md §3.1). `ClaudeVoice --island-gallery`. (Stub; the real window lands next.)

import AppKit
import SwiftUI

enum IslandGallery {
    static var requested: Bool { CommandLine.arguments.contains("--island-gallery") }
    static func show() {}
}
