// Avatar — Jarvis's resting face. It is the existing `Orb` (eyes, blink, pointer gaze, happy on
// done, curious while listening, sleepy at night), drawn at menu-bar size. Click it and it bounces,
// then opens the notch. Orb's TimelineView pauses while the notch is hidden, so nothing loops
// when nobody can see it.

import SwiftUI

struct RestAvatar: View {
    @ObservedObject var model: NotchModel
    var onOpen: () -> Void
    @State private var bounce = false

    var body: some View {
        Orb(model: model)
            .scaleEffect(bounce ? 1.22 : 1)
            .offset(y: bounce ? -2.5 : 0)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(Motion.reduce ? .easeOut(duration: 0.12) : .spring(response: 0.2, dampingFraction: 0.4)) {
                    bounce = true
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                    withAnimation(Motion.state) { bounce = false }
                }
                onOpen()
            }
    }
}
