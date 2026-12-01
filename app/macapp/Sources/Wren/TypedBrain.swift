// TypedBrain — Apple's on-device foundation model with typed (guided) output.
//
// Why: the system model is already resident (no 3 GB llama-server to load, no 8 s warm-up,
// no fan), and guided generation decodes straight into Swift types, so there is no JSON to
// repair and no free text to second-guess: the model can only answer in the shape we ask for.
// Used for live meeting insights and dictation polish; LocalBrain (Qwen) stays the fallback.
//
// Needs macOS 26 with Apple Intelligence on, and an SDK that ships FoundationModels
// (Command Line Tools 26+). Built with an older SDK, this file compiles to "unavailable".

import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

enum TypedBrain {
    /// The system model is installed, enabled and ready.
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) { return SystemLanguageModel.default.isAvailable }
        #endif
        return false
    }

    /// Why it isn't available (for the log), or nil.
    static var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return nil
            case .unavailable(let r): return "\(r)"
            }
        }
        return "needs macOS 26"
        #else
        return "built without the FoundationModels SDK (install Command Line Tools 26)"
        #endif
    }

    /// Live meeting insights, typed. nil = model unavailable or failed (caller falls back).
    static func insights(system: String, user: String, timeout: TimeInterval = 12) -> [MeetingInsight]? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isAvailable {
            return blocking(timeout) {
                let s = LanguageModelSession(instructions: system)
                let r = try await s.respond(to: user, schema: Schemas.insights, options: GenerationOptions(temperature: 0.1))
                guard case .structure(let props, _) = r.content.kind, let list = props["insights"],
                      case .array(let items) = list.kind else { return [] }
                return items.prefix(2).compactMap { g -> MeetingInsight? in
                    guard case .structure(let f, _) = g.kind else { return nil }
                    func str(_ k: String) -> String? { if let v = f[k], case .string(let x) = v.kind { return x }; return nil }
                    let t = (str("text") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard t.count > 8, let kind = str("kind") else { return nil }
                    let src = str("source")?.trimmingCharacters(in: .whitespaces)
                    return MeetingInsight(kind: kind, text: String(t.prefix(160)), source: (src?.isEmpty ?? true) ? nil : src)
                }
            }
        }
        #endif
        return nil
    }

    /// Dictation clean-up. nil = unavailable or failed.
    static func polish(_ prompt: String, timeout: TimeInterval = 6) -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isAvailable {
            return blocking(timeout) { () -> String in
                let s = LanguageModelSession(instructions: "You clean up dictated text. Keep the speaker's words and meaning; fix punctuation, casing and obvious speech-to-text slips. Never add content.")
                let r = try await s.respond(to: prompt, schema: Schemas.polished, options: GenerationOptions(temperature: 0))
                guard case .structure(let f, _) = r.content.kind, let v = f["text"], case .string(let t) = v.kind else { return "" }
                return t.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        #endif
        return nil
    }

    /// Load the model's weights ahead of the first request (cheap; the OS manages memory).
    static func prewarm() {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isAvailable { LanguageModelSession().prewarm() }
        #endif
    }

    // MARK: Plumbing

    private final class Box<T>: @unchecked Sendable { var value: T? }

    /// Run async model work from the synchronous queues the app uses, with a hard timeout.
    private static func blocking<T>(_ timeout: TimeInterval, _ work: @escaping @Sendable () async throws -> T) -> T? {
        let sem = DispatchSemaphore(value: 0)
        let box = Box<T>()
        let task = Task.detached(priority: .userInitiated) {
            do { box.value = try await work() } catch { wrenLog("typed brain: \(error)") }
            sem.signal()
        }
        if sem.wait(timeout: .now() + timeout) == .timedOut { task.cancel(); wrenLog("typed brain: timed out"); return nil }
        return box.value
    }
}

#if canImport(FoundationModels)
/// Schemas built at runtime: the @Generable macros ship only with full Xcode, not the Command Line Tools.
@available(macOS 26.0, *)
enum Schemas {
    static let insights: GenerationSchema = {
        let kind = DynamicGenerationSchema(name: "Kind", description: "fact = a product capability from the knowledge base; decision or action = only what was actually said",
                                           anyOf: ["fact", "decision", "action"])
        let item = DynamicGenerationSchema(name: "Insight", properties: [
            .init(name: "kind", schema: DynamicGenerationSchema(referenceTo: "Kind")),
            .init(name: "text", description: "At most 140 characters, plain English, nothing that wasn't said or in the knowledge base",
                  schema: DynamicGenerationSchema(type: String.self)),
            .init(name: "source", description: "Knowledge-base file name for a fact; omit otherwise",
                  schema: DynamicGenerationSchema(type: String.self), isOptional: true),
        ])
        let root = DynamicGenerationSchema(name: "InsightBatch", properties: [
            .init(name: "insights", description: "0 to 2 insights the user can use right now. Usually empty.",
                  schema: DynamicGenerationSchema(arrayOf: DynamicGenerationSchema(referenceTo: "Insight"), minimumElements: 0, maximumElements: 2)),
        ])
        return try! GenerationSchema(root: root, dependencies: [item, kind])
    }()

    static let polished: GenerationSchema = {
        let root = DynamicGenerationSchema(name: "Polished", properties: [
            .init(name: "text", description: "The cleaned dictation, nothing else", schema: DynamicGenerationSchema(type: String.self)),
        ])
        return try! GenerationSchema(root: root, dependencies: [])
    }()
}
#endif
