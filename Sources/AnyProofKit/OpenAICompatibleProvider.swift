import Foundation
import WaCore

/// Any server speaking the OpenAI chat-completions API: Ollama, LM Studio, vLLM, RunPod, OpenRouter, OpenAI. The
/// address must pass `ConnectionURLPolicy`; the key is optional and read from the Keychain per request.
public final class OpenAICompatibleProvider: AssistProvider, @unchecked Sendable {
    public static let providerName = "openai-compatible"
    public static let openAIURL = URL(string: "https://api.openai.com/v1")!
    /// Lowest reasoning effort first; a model refusing one value gets the next, and none at all after the last.
    static let effortLadder = ["none", "minimal", "low"]
    private static let timeout: TimeInterval = 60

    private let baseURL: URL
    private let model: String
    private let credentialId: String
    private let credentials: KeychainCredentialSource
    private let instruction: String?
    private let transport: ProviderTransport
    /// Request settings a server has refused once (OpenAI's reasoning models want `max_completion_tokens` and no
    /// temperature; older servers lack `response_format`), so later requests leave them out from the start.
    private struct Adaptations {
        var completionTokens = false
        var noTemperature = false
        var noSchema = false
        /// Index into `effortLadder`; nil sends no reasoning effort.
        var effortStep: Int?
    }

    private static let maxAdaptiveRetries = 6
    private let lock = NSLock()
    private var adaptations = Adaptations()

    public init(baseURL: URL, model: String, credentialId: String, credentials: KeychainCredentialSource = KeychainCredentialSource(),
                instruction: String? = nil, openAI: Bool = false, configuration: URLSessionConfiguration = .ephemeral) {
        // OpenAI itself: modern token cap and default temperature from the start, and reasoning kept as short as allowed.
        if openAI { adaptations = Adaptations(completionTokens: true, noTemperature: true, effortStep: 0) }
        self.baseURL = baseURL
        self.model = model
        self.credentialId = credentialId
        self.credentials = credentials
        self.instruction = instruction
        transport = ProviderTransport(configuration: configuration)
    }

    public func providerId() -> String { Self.providerName }

    public func generate(request: AssistRequest) throws -> AssistResponse {
        guard ConnectionURLPolicy.problem(baseURL.absoluteString) == nil else { throw ProviderError.ConsentRequired }
        let key = (try? credentials.credential(providerId: credentialId)).map(AnthropicProvider.normalized)
        let system = Tone.instructions(request.instructions, tonePrompt: instruction)
            + " Reply with JSON only: {\"suggestions\":[{\"sentence\":<number>,\"rewrite\":<text>,\"category\":<one of "
            + AssistReply.categories.joined(separator: ", ") + ">}]}."
        let messages = [["role": "system", "content": system], ["role": "user", "content": assistPrompt(sentences: request.sentences)]]
        var current = lock.withLock { adaptations }
        var (data, status) = (Data(), 0)
        for _ in 0...Self.maxAdaptiveRetries {
            let body = Self.body(model: model, messages: messages, maxTokens: Int(request.maxOutputTokens), adaptations: current)
            (data, status) = try transport.send(Self.urlRequest(baseURL, path: "chat/completions", key: key, body: body),
                                                requestId: request.correlation.requestId)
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

    private static func body(model: String, messages: [[String: String]], maxTokens: Int, adaptations: Adaptations) -> [String: Any] {
        var body: [String: Any] = ["model": model, "messages": messages]
        body[adaptations.completionTokens ? "max_completion_tokens" : "max_tokens"] = maxTokens
        if !adaptations.noTemperature { body["temperature"] = 0 }
        if let step = adaptations.effortStep { body["reasoning_effort"] = effortLadder[step] }
        if !adaptations.noSchema {
            // Strict mode is what OpenAI and Anthropic's compatibility layer need for guaranteed JSON; others ignore it.
            body["response_format"] = ["type": "json_schema", "json_schema": ["name": "suggestions", "strict": true, "schema": AssistReply.schema]]
        }
        return body
    }

    /// The settings to change after a 400, read from the server's error text; nil when nothing more can be changed.
    private static func adapted(_ current: Adaptations, toRejection data: Data) -> Adaptations? {
        let error = String(decoding: data, as: UTF8.self).lowercased()
        var next = current
        if error.contains("reasoning_effort"), let step = current.effortStep {
            next.effortStep = step + 1 < effortLadder.count ? step + 1 : nil
        } else if error.contains("max_tokens") && !current.completionTokens {
            next.completionTokens = true
        } else if error.contains("temperature") && !current.noTemperature {
            next.noTemperature = true
        } else if !current.noSchema {
            // Servers that do not know `response_format` rarely name it, so an unexplained 400 drops it.
            next.noSchema = true
        } else {
            return nil
        }
        return next
    }

    public static func test(baseURL: URL, model: String, key: String?, configuration: URLSessionConfiguration = .ephemeral) async -> ConnectionTest {
        // No token cap or temperature: reasoning models refuse `max_tokens` and a non-default temperature.
        let body: [String: Any] = ["model": model, "messages": [["role": "user", "content": "Reply with: ok"]]]
        return await ProviderTransport.test(urlRequest(baseURL, path: "chat/completions", key: key, body: body), configuration: configuration)
    }

    /// The models the server offers (Ollama lists the ones installed); nil when the listing fails.
    public static func models(baseURL: URL, key: String?, configuration: URLSessionConfiguration = .ephemeral) async -> [String]? {
        await ProviderTransport.modelIds(urlRequest(baseURL, path: "models", key: key, body: nil), configuration: configuration)
    }

    /// OpenAI's listing also holds image, audio, embedding and moderation models; only text chat models are kept.
    public static func chatModels(_ ids: [String]) -> [String] {
        let other = ["audio", "realtime", "tts", "transcribe", "whisper", "embedding", "image", "dall-e", "moderation", "search", "computer-use", "codex"]
        return ids.filter { id in
            (id.hasPrefix("gpt-") || id.range(of: #"^o[0-9]"#, options: .regularExpression) != nil) && !other.contains { id.contains($0) }
        }
    }

    private static func urlRequest(_ baseURL: URL, path: String, key: String?, body: [String: Any]?) -> URLRequest {
        var urlRequest = URLRequest(url: baseURL.appendingPathComponent(path), timeoutInterval: timeout)
        urlRequest.httpMethod = body == nil ? "GET" : "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "content-type")
        if let key, !key.isEmpty { urlRequest.setValue("Bearer \(key)", forHTTPHeaderField: "authorization") }
        urlRequest.httpBody = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        return urlRequest
    }

    private func parse(_ data: Data, sentenceCount: Int) throws -> AssistResponse {
        guard let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (envelope["choices"] as? [[String: Any]])?.first else { throw ProviderError.SchemaViolation }
        if choice["finish_reason"] as? String == "length" { throw ProviderError.Unavailable }
        guard let text = (choice["message"] as? [String: Any])?["content"] as? String else { throw ProviderError.SchemaViolation }
        let usage = envelope["usage"] as? [String: Any]
        return AssistResponse(model: model, items: try AssistReply.items(fromJSONText: text, sentenceCount: sentenceCount),
                              inputTokens: (usage?["prompt_tokens"] as? Int).map { UInt32($0) },
                              outputTokens: (usage?["completion_tokens"] as? Int).map { UInt32($0) })
    }
}
