import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

// Apple's on-device language model (Foundation Models, macOS 26 and later, Apple Intelligence on):
// nothing leaves the Mac. Used to find bookmarks by a loose description and to summarize pages.
// Commands are synchronous, so each call waits for the model off the calling thread; the app
// runs these commands in a background task, never on the main thread.

public enum LocalModel {
    /// Whether the model can be used now (and if not, why not).
    public static var status: (ok: Bool, why: String) {
        #if canImport(FoundationModels)
        if #available(macOS 26, iOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return (true, "")
            case .unavailable(let reason): return (false, "Apple's on-device model is unavailable: \(reason)")
            }
        }
        #endif
        return (false, "Apple's on-device model needs macOS 26 or later")
    }

    /// One answer to PROMPT, or nil if the model is unavailable or declines (its guardrails).
    /// `transform` loosens the guardrails for summarizing text the user brought (a page).
    public static func ask(_ instructions: String, _ prompt: String, transform: Bool = false) -> String? {
        #if canImport(FoundationModels)
        guard #available(macOS 26, iOS 26, *), status.ok else { return nil }
        final class Box: @unchecked Sendable { var text: String? }
        let box = Box(), done = DispatchSemaphore(value: 0)
        Task.detached {
            let model = transform ? SystemLanguageModel(guardrails: .permissiveContentTransformations) : SystemLanguageModel.default
            let session = LanguageModelSession(model: model, instructions: instructions)
            box.text = try? await session.respond(to: prompt, options: GenerationOptions(samplingMode: .greedy)).content
            done.signal()
        }
        done.wait()
        return box.text
        #else
        return nil
        #endif
    }
}
