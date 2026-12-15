import Foundation
import FoundationModels
import WaCore

private let assistCategoryNames = ["clarity", "tone", "conciseness", "word_choice", "fluency"]

@available(macOS 26.0, *)
@Generable
public struct SentenceSuggestionList {
    @Guide(description: "One entry per input sentence")
    public var items: [SentenceSuggestion]
}

@available(macOS 26.0, *)
@Generable
public struct SentenceSuggestion {
    @Guide(description: "The number in brackets before the sentence")
    public var sentenceId: Int
    @Guide(description: "The improved sentence, or an empty string when no change is needed")
    public var rewrite: String
    @Guide(.anyOf(assistCategoryNames))
    public var category: String
}

/// Apple Foundation Models behind the core's AssistProvider port. The core calls `generate` on its own call
/// thread, so blocking here never blocks the host's main thread; `cancel` cancels the Swift task.
@available(macOS 26.0, *)
public final class AppleFMProvider: AssistProvider, @unchecked Sendable {
    private let instruction: String?

    /// `instruction` is a tone's prompt, for the blue layer; nil is the plain red layer.
    public init(instruction: String? = nil) {
        self.instruction = instruction
    }
    /// True when the on-device model can run now.
    public static var isAvailable: Bool { if case .available = SystemLanguageModel.default.availability { return true } else { return false } }
    private let lock = NSLock()
    private var running: [UInt64: Task<GeneratedContent, Error>] = [:]
    private var cancelledEarly: Set<UInt64> = []

    public func providerId() -> String { "apple-fm" }

    public func generate(request: AssistRequest) throws -> AssistResponse {
        let requestId = request.correlation.requestId
        let prompt = assistPrompt(sentences: request.sentences)
        let options = GenerationOptions(temperature: 0, maximumResponseTokens: Int(request.maxOutputTokens))
        let instructions = Tone.instructions(request.instructions, tonePrompt: instruction)
        let checkedCount = request.sentences.filter { !$0.isContext }.count
        let schema: GenerationSchema
        do { schema = try Self.schema(sentenceCount: checkedCount) } catch { throw ProviderError.SchemaViolation }
        let task = Task {
            let session = LanguageModelSession(instructions: instructions)
            return try await session.respond(to: prompt, schema: schema, options: options).content
        }
        lock.withLock {
            running[requestId] = task
            if cancelledEarly.remove(requestId) != nil { task.cancel() }
        }
        let done = DispatchSemaphore(value: 0)
        let outcome = OutcomeBox()
        Task {
            outcome.value = await task.result
            done.signal()
        }
        done.wait()
        lock.withLock { running[requestId] = nil }
        switch outcome.value {
        case .success(let content):
            return AssistResponse(model: "system-default", items: try Self.items(content, sentenceCount: checkedCount),
                                  inputTokens: nil, outputTokens: nil)
        case .failure(let error):
            throw providerError(error)
        case .none:
            throw ProviderError.Transport
        }
    }

    /// One required property per sentence, so the model cannot repeat, invent or omit a sentence id. An open-ended
    /// array let it keep emitting items for a single sentence until the output cap truncated the JSON.
    static func schema(sentenceCount: Int) throws -> GenerationSchema {
        let suggestion = DynamicGenerationSchema(name: "Suggestion", properties: [
            .init(name: "rewrite", description: "The improved sentence, or an empty string when no change is needed",
                  schema: DynamicGenerationSchema(type: String.self)),
            .init(name: "category", schema: DynamicGenerationSchema(name: "Category", anyOf: assistCategoryNames)),
        ])
        let root = DynamicGenerationSchema(name: "SentenceSuggestions", properties: (0..<sentenceCount).map { index in
            .init(name: propertyName(index), description: "For the sentence numbered [\(index)]",
                  schema: DynamicGenerationSchema(referenceTo: "Suggestion"))
        })
        return try GenerationSchema(root: root, dependencies: [suggestion])
    }

    static func items(_ content: GeneratedContent, sentenceCount: Int) throws -> [AssistItem] {
        do {
            return try (0..<sentenceCount).map { index in
                let suggestion = try content.value(GeneratedContent.self, forProperty: propertyName(index))
                let rewrite = try suggestion.value(String.self, forProperty: "rewrite")
                return AssistItem(sentenceId: UInt32(index), rewrite: rewrite.isEmpty ? nil : rewrite,
                                  category: try suggestion.value(String.self, forProperty: "category"))
            }
        } catch {
            throw ProviderError.SchemaViolation
        }
    }

    private static func propertyName(_ index: Int) -> String { "sentence_\(index)" }

    public func cancel(requestId: UInt64) {
        lock.withLock {
            if let task = running[requestId] { task.cancel() } else { cancelledEarly.insert(requestId) }
        }
    }

    /// Error counts by Foundation Models case name only (never the error's description, which may carry text).
    public private(set) var errorCounts: [String: Int] = [:]

    private func providerError(_ error: Error) -> ProviderError {
        let (name, mapped): (String, ProviderError) = {
            if error is CancellationError { return ("cancellation", .Cancelled) }
            guard let generationError = error as? LanguageModelSession.GenerationError else { return ("other", .Transport) }
            switch generationError {
            case .exceededContextWindowSize: return ("exceededContextWindowSize", .ContextExceeded)
            case .guardrailViolation: return ("guardrailViolation", .Refused)
            case .refusal: return ("refusal", .Refused)
            case .decodingFailure: return ("decodingFailure", .SchemaViolation)
            case .assetsUnavailable: return ("assetsUnavailable", .Unavailable)
            default: return ("otherGenerationError", .Transport)
            }
        }()
        lock.withLock { errorCounts[name, default: 0] += 1 }
        return mapped
    }
}

@available(macOS 26.0, *)
private final class OutcomeBox: @unchecked Sendable {
    var value: Result<GeneratedContent, Error>?
}
