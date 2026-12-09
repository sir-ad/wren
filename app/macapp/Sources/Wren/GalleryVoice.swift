// GalleryVoice: the voice journey in the Island Gallery, the states people see most.
//
// Phase 3: listening, transcribing, thinking (with its trace, and escalated), speaking, answers (short,
// paragraphs, markdown, long), a typed answer, the non-answer, the sign-in failure, and dictation. Each tile is the
// real `Island` fed a fixture model (GalleryFixtures.open), with the pointer off so the turn's own layout shows.
// Screen share isn't drawn here: the island isn't drawn at all while sharing.

import SwiftUI

@objc(WrenGalleryVoice)
final class GalleryVoice: NSObject, GalleryProvider {
    var galleryTitle: String { "Voice: a turn, end to end" }

    private static let turn = GalleryFixtures.openSize
    private static let tall = CGSize(width: GalleryFixtures.openSize.width, height: 520)
    /// Room for an answer at its full budget (the fixture model's screen is 900 pt: 540 pt).
    private static let full = CGSize(width: GalleryFixtures.openSize.width, height: 620)

    /// A turn tile: the phase and the turn's fields, no hover.
    @MainActor private func tile(_ title: String, size: CGSize = GalleryVoice.turn,
                                 _ set: @escaping (NotchModel) -> Void) -> GalleryTile {
        GalleryFixtures.open(title, size: size, GalleryFixtures.inputs()) { m in
            m.hovering = false
            m.turnStart = Date().addingTimeInterval(-4)
            set(m)
        }
    }

    @MainActor func galleryTiles() -> [GalleryTile] {
        let q = "What's left on the payroll release?"
        let steps = [NotchActivity(symbol: "calendar", text: "Reading your calendar"),
                     NotchActivity(symbol: "envelope", text: "Checking mail from Leo"),
                     NotchActivity(symbol: "checklist", text: "Looking at PAY-412")]
        let short = "Two things: the tax table update, which Leo ships Thursday, and sign-off from finance."
        let paragraphs = """
            Two things are left before the payroll release.

            The tax table update is with Leo; he said Thursday in this morning's thread, and the PR is open but not reviewed.

            Finance still has to sign off on the arrears rounding. Tara asked for the test run on Friday's data, which hasn't been shared yet.
            """
        let markdown = """
            ## Payroll release: what's left

            - **Tax table update**: Leo, Thursday (PR open, not reviewed)
            - **Arrears rounding sign-off**: finance, waiting on Friday's test run
            - `PAY-412` is the only blocker in Jira

            Next step: ask Tara whether Friday's run can go out today.
            """
        let mixed = """
            Arrears rounding, by pay group:

            | Group | Rounding | Since |
            |---|---|---|
            | Monthly | Nearest rupee | April |
            | Weekly | Down, to 50 paise | June |

            > Finance: "Hold the weekly change until the Friday test run is signed."

            ```
            round(arrears, to: .nearest, unit: 1)
            ```

            1. Share Friday's test run with Tara
            2. Ask Leo to merge the tax table PR
            """
        let web = [NotchActivity(symbol: "globe", text: "Searching the web"),
                   NotchActivity(symbol: "sparkles", text: "Thinking deeper")]
        let long = (1...7).map { i in
            "Point \(i): the carry-forward rules changed in the last release, so employees on the old pay groups keep the 30-day cap until the next financial year, while everyone migrated after April follows the new statutory cap."
        }.joined(separator: "\n\n")

        return [
            // Listening
            tile("Listening · quiet room, nothing said yet") { m in m.phase = .listening; m.level = 0.12 },
            tile("Listening · live captions while you talk") { m in m.phase = .listening; m.level = 0.7; m.heard = q },
            tile("Transcribing") { m in m.phase = .transcribing; m.heard = q },
            // Thinking
            tile("Thinking · first step") { m in
                m.phase = .thinking; m.heard = q; m.activity = steps[0]; m.trace = [steps[0]]
            },
            tile("Thinking · a trace of three steps", size: Self.tall) { m in
                m.phase = .thinking; m.heard = q; m.activity = steps[2]; m.trace = steps
            },
            tile("Thinking deeper (escalated to Opus)") { m in
                m.phase = .thinking; m.heard = "Compare the two payroll vendors on cost and risk for next year"
                m.activity = NotchActivity(symbol: "brain", text: "Thinking deeper")
                m.trace = [m.activity!]
            },
            // Answers
            tile("Speaking · short answer") { m in m.phase = .speaking; m.heard = q; m.reply = short; m.level = 0.5 },
            tile("Speaking · answered on the Mac") { m in
                m.phase = .speaking; m.heard = "What's next?"; m.reply = "Payroll sync at 3, with Tara and Jordan."
                m.answeredOnDevice = true
            },
            tile("Speaking · a long answer still arriving", size: Self.tall) { m in
                m.phase = .speaking; m.heard = q; m.reply = String(paragraphs.prefix(170)); m.trace = [steps[1]]
            },
            tile("Answer · three paragraphs", size: Self.tall) { m in m.phase = .done; m.heard = q; m.reply = paragraphs },
            tile("Answer · markdown, from calendar, mail and Jira", size: Self.full) { m in
                m.phase = .done; m.heard = q; m.reply = markdown; m.trace = steps
            },
            tile("Answer · a table, a quote, code and steps", size: Self.full) { m in
                m.phase = .done; m.heard = "How does arrears rounding work now?"; m.reply = mixed
            },
            tile("Answer · long: grows to the budget, then scrolls", size: Self.full) { m in
                m.phase = .done; m.heard = q; m.reply = long
            },
            tile("Answer · thought deeper, from the web") { m in
                m.phase = .done; m.heard = "Compare the two payroll vendors on cost and risk"; m.trace = web
                m.reply = "Vendor B is cheaper by about 12% a year, but Vendor A has the better record on statutory updates."
            },
            tile("Typed answer · on screen only", size: Self.full) { m in
                m.phase = .done; m.heard = q; m.reply = markdown; m.speakSilently = true
            },
            GalleryFixtures.open("Home · the last answer, two lines and Open", GalleryFixtures.inputs()) { m in
                m.reply = markdown
            },
            tile("Done · short") { m in m.phase = .done; m.heard = "Set a timer for 10 minutes"; m.reply = "Timer set for 10 minutes." },
            tile("Didn't catch that") { m in m.phase = .done; m.heard = ""; m.reply = "Didn't catch that." },
            tile("Sign-in failure") { m in m.phase = .attention(ModelRouter.signInHelp) },
            // Dictation
            tile("Dictating into Notes") { m in m.phase = .dictating; m.dictApp = "Notes"; m.level = 0.6 },
            tile("Dictating · locked (hands-free)") { m in m.phase = .dictating; m.dictApp = "Notes"; m.dictLocked = true; m.level = 0.4 },
            tile("Dictation · processing") { m in m.phase = .dictProcessing; m.dictApp = "Notes" },
            tile("Dictation · done") { m in m.phase = .dictDone("42 words into Notes"); m.dictApp = "Notes" },
            tile("Dictation · failed") { m in m.phase = .dictFailed("Mic unavailable") },
        ]
    }
}
