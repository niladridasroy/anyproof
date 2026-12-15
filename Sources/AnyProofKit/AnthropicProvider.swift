import Foundation
import WaCore

/// Claude over the Anthropic Messages API behind the core's AssistProvider port. The key is read from the Keychain
/// per request and never stored, logged or put in an error.
public final class AnthropicProvider: AssistProvider, @unchecked Sendable {
    public static let providerName = "anthropic"
    public static let defaultModel = "claude-haiku-5-5"
    private static let api = URL(string: "https://api.anthropic.com/v1")!
    private static let apiVersion = "2026-10-21"
    private static let timeout: TimeInterval = 30

    private let credentials: KeychainCredentialSource
    private let credentialId: String
    private let model: String
    private let instruction: String?
    private let promptCaching: Bool
    private let transport: ProviderTransport
    private let lock = NSLock()
    private var adaptations = Adaptations()

    /// How each model lets thinking be turned off differs, and a model says so in its 400: Haiku 5.5 and Opus 5 take
    /// `disabled`, Sonnet 5.5 wants `between_tools`, Opus 5.5 and Fable allow neither, older Haiku has no effort.
    struct Adaptations: Equatable {
        enum Thinking: Equatable { case disabled, betweenTools, modelDefault }
        var thinking = Thinking.disabled
        var sendEffort = true
    }

    private static let maxAdaptiveRetries = 3
    /// With thinking left on, the reply needs room for thinking as well as the JSON.
    private static let tokensWithThinking = 4_096

    /// `credentialId` is the Keychain account holding this connection's key.
    public init(model: String = AnthropicProvider.defaultModel, credentialId: String = AnthropicProvider.providerName,
                credentials: KeychainCredentialSource = KeychainCredentialSource(), instruction: String? = nil,
                promptCaching: Bool = false, configuration: URLSessionConfiguration = .ephemeral) {
        self.model = model
        self.promptCaching = promptCaching
        self.credentialId = credentialId
        self.credentials = credentials
        self.instruction = instruction
        transport = ProviderTransport(configuration: configuration)
    }

    public func providerId() -> String { Self.providerName }

    public static func normalized(_ key: String) -> String {
        key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func generate(request: AssistRequest) throws -> AssistResponse {
        let key: String
        do { key = Self.normalized(try credentials.credential(providerId: credentialId)) } catch { throw ProviderError.CredentialUnavailable }
        var current = lock.withLock { adaptations }
        var (data, status) = (Data(), 0)
        for _ in 0...Self.maxAdaptiveRetries {
            var body = Self.body(model: model, maxTokens: Int(request.maxOutputTokens), adaptations: current, withSchema: true)
            body["system"] = system(Tone.instructions(request.instructions, tonePrompt: instruction))
            body["messages"] = [["role": "user", "content": assistPrompt(sentences: request.sentences)]]
            (data, status) = try transport.send(Self.urlRequest(path: "messages", key: key, body: body), requestId: request.correlation.requestId)
            guard status == 400, let adapted = Self.adapted(current, toRejection: data) else { break }
            current = adapted
            lock.withLock { adaptations = adapted }
        }
        switch status {
        case 200: break
        case 401, 403: throw ProviderError.CredentialUnavailable
        default: throw ProviderError.Unavailable
        }
        return try parse(data, sentenceCount: request.sentences.filter { !$0.isContext }.count)
    }

    public func cancel(requestId: UInt64) {
        transport.cancel(requestId: requestId)
    }

    /// With caching on, the instructions (the part that repeats between requests) end in a cache breakpoint; prompts
    /// under the model's minimum (512 tokens on Haiku 5.5) are simply not cached, with no error.
    private func system(_ text: String) -> Any {
        guard promptCaching else { return text }
        return [["type": "text", "text": text, "cache_control": ["type": "ephemeral"]]]
    }

    static func body(model: String, maxTokens: Int, adaptations: Adaptations, withSchema: Bool) -> [String: Any] {
        var body: [String: Any] = ["model": model]
        switch adaptations.thinking {
        case .disabled:
            body["thinking"] = ["type": "disabled"]
            body["max_tokens"] = maxTokens
        case .betweenTools:
            body["thinking"] = ["type": "between_tools"]
            body["max_tokens"] = maxTokens
        case .modelDefault:
            body["max_tokens"] = max(maxTokens, tokensWithThinking)
        }
        var output: [String: Any] = [:]
        if adaptations.sendEffort { output["effort"] = "low" }
        if withSchema { output["format"] = ["type": "json_schema", "schema": AssistReply.schema] }
        if !output.isEmpty { body["output_config"] = output }
        return body
    }

    /// The next settings to try after a 400, read from the error text; nil when nothing more can be changed.
    static func adapted(_ current: Adaptations, toRejection data: Data) -> Adaptations? {
        let error = String(decoding: data, as: UTF8.self).lowercased()
        var next = current
        if error.contains("between_tools") && current.thinking == .disabled {
            next.thinking = .betweenTools
        } else if error.contains("thinking") && current.thinking != .modelDefault {
            next.thinking = .modelDefault
        } else if error.contains("effort") && current.sendEffort {
            next.sendEffort = false
        } else {
            return nil
        }
        return next
    }

    /// One small request that adapts like a real one, so a wrong key or model shows up in setup, not while typing.
    public static func test(key: String, model: String = defaultModel, configuration: URLSessionConfiguration = .ephemeral) async -> ConnectionTest {
        var adaptations = Adaptations()
        var result = ConnectionTest.failed
        for _ in 0...maxAdaptiveRetries {
            var body = Self.body(model: model, maxTokens: 64, adaptations: adaptations, withSchema: false)
            body["messages"] = [["role": "user", "content": "Reply with: ok"]]
            let request = urlRequest(path: "messages", key: normalized(key), body: body)
            configuration.urlCache = nil
            let session = URLSession(configuration: configuration)
            defer { session.invalidateAndCancel() }
            guard let (data, response) = try? await session.data(for: request), let status = (response as? HTTPURLResponse)?.statusCode else {
                return .noNetwork
            }
            switch status {
            case 200: return .works
            case 401, 403: return .invalidKey
            case 404: return .modelNotFound
            case 429: return .rateLimited
            case 400:
                guard let next = adapted(adaptations, toRejection: data) else { return .failed }
                adaptations = next
            default: return .failed
            }
            result = .failed
        }
        return result
    }

    /// The Claude models this key can use; nil when the listing fails.
    public static func models(key: String, configuration: URLSessionConfiguration = .ephemeral) async -> [String]? {
        await ProviderTransport.modelIds(urlRequest(path: "models?limit=100", key: normalized(key), body: nil), configuration: configuration)
    }

    private static func urlRequest(path: String, key: String, body: [String: Any]?) -> URLRequest {
        var urlRequest = URLRequest(url: URL(string: "\(api.absoluteString)/\(path)")!, timeoutInterval: timeout)
        urlRequest.httpMethod = body == nil ? "GET" : "POST"
        urlRequest.setValue(key, forHTTPHeaderField: "x-api-key")
        urlRequest.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        urlRequest.setValue("application/json", forHTTPHeaderField: "content-type")
        urlRequest.httpBody = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        return urlRequest
    }

    private func parse(_ data: Data, sentenceCount: Int) throws -> AssistResponse {
        guard let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ProviderError.SchemaViolation }
        if envelope["stop_reason"] as? String == "refusal" { throw ProviderError.Refused }
        if envelope["stop_reason"] as? String == "max_tokens" { throw ProviderError.Unavailable }
        let blocks = envelope["content"] as? [[String: Any]] ?? []
        guard let text = blocks.first(where: { $0["type"] as? String == "text" })?["text"] as? String else {
            throw ProviderError.SchemaViolation
        }
        let usage = envelope["usage"] as? [String: Any]
        return AssistResponse(model: model, items: try AssistReply.items(fromJSONText: text, sentenceCount: sentenceCount),
                              inputTokens: (usage?["input_tokens"] as? Int).map { UInt32($0) },
                              outputTokens: (usage?["output_tokens"] as? Int).map { UInt32($0) })
    }
}
