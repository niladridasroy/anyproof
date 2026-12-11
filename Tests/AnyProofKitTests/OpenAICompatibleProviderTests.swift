import Foundation
import XCTest
@testable import AnyProofKit
import WaCore

final class OpenAICompatibleProviderTests: XCTestCase {
    private let service = "io.github.anyproof.AnyProof.tests.openai"
    private var credentials: KeychainCredentialSource!
    private var configuration: URLSessionConfiguration!
    private let base = URL(string: "http://localhost:11434/v1")!

    override func setUp() {
        credentials = KeychainCredentialSource(service: service)
        credentials.remove(providerId: "server-1")
        configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AnthropicStubProtocol.self]
        AnthropicStubProtocol.status = 200
        AnthropicStubProtocol.captured = []
        AnthropicStubProtocol.capturedBodies = []
        AnthropicStubProtocol.queue = []
        AnthropicStubProtocol.responseBody = Self.reply(content: #"{"suggestions":[]}"#)
    }

    override func tearDown() {
        credentials.remove(providerId: "server-1")
    }

    private static func reply(content: String, finish: String = "stop") -> Data {
        try! JSONSerialization.data(withJSONObject: [
            "choices": [["message": ["role": "assistant", "content": content], "finish_reason": finish]],
            "usage": ["prompt_tokens": 20, "completion_tokens": 5],
        ])
    }

    private func request(sentences: [String] = ["Their here."]) -> AssistRequest {
        AssistRequest(correlation: AssistCorrelation(fieldId: "t", revision: 1, requestId: 1), task: .sentenceSuggest,
                      instructions: "Fix the sentences.",
                      sentences: sentences.enumerated().map { AssistSentence(sentenceId: UInt32($0.offset), text: $0.element) },
                      maxOutputTokens: 256)
    }

    private func provider(baseURL: URL? = nil, instruction: String? = nil) -> OpenAICompatibleProvider {
        OpenAICompatibleProvider(baseURL: baseURL ?? base, model: "llama3.2", credentialId: "server-1", credentials: credentials,
                                 instruction: instruction, configuration: configuration)
    }

    private func body(_ index: Int = 0) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: AnthropicStubProtocol.capturedBodies[index]) as? [String: Any])
    }

    func testRequestGoesToChatCompletionsWithModelSchemaAndNoKey() throws {
        _ = try provider().generate(request: request())
        let sent = try XCTUnwrap(AnthropicStubProtocol.captured.first)
        XCTAssertEqual(sent.url?.absoluteString, "http://localhost:11434/v1/chat/completions")
        XCTAssertNil(sent.value(forHTTPHeaderField: "authorization"))
        let sentBody = try body()
        XCTAssertEqual(sentBody["model"] as? String, "llama3.2")
        let format = sentBody["response_format"] as? [String: Any]
        XCTAssertEqual(format?["type"] as? String, "json_schema")
        XCTAssertEqual((format?["json_schema"] as? [String: Any])?["strict"] as? Bool, true)
        let messages = try XCTUnwrap(sentBody["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.first?["role"] as? String, "system")
        XCTAssertTrue((messages.first?["content"] as? String)?.hasPrefix("Fix the sentences.") == true)
    }

    func testSavedKeyIsSentAsBearer() throws {
        try credentials.store(" sk-run-1 ", providerId: "server-1")
        _ = try provider(baseURL: URL(string: "https://pod.runpod.net/v1")!).generate(request: request())
        XCTAssertEqual(AnthropicStubProtocol.captured.first?.value(forHTTPHeaderField: "authorization"), "Bearer sk-run-1")
    }

    func testFencedJSONRewritesMapToSentences() throws {
        AnthropicStubProtocol.responseBody = Self.reply(content: "```json\n{\"suggestions\":[{\"sentence\":1,\"rewrite\":\"They're here.\",\"category\":\"fluency\"}]}\n```")
        let response = try provider().generate(request: request(sentences: ["Fine.", "Their here."]))
        XCTAssertEqual(response.items.map(\.rewrite), [nil, "They're here."])
        XCTAssertEqual(response.inputTokens, 20)
        XCTAssertEqual(response.model, "llama3.2")
    }

    func testServerRejectingSchemaIsRetriedWithoutIt() throws {
        AnthropicStubProtocol.status = 400
        XCTAssertThrowsError(try provider().generate(request: request()))
        XCTAssertEqual(AnthropicStubProtocol.capturedBodies.count, 2)
        XCTAssertNotNil(try body(0)["response_format"])
        XCTAssertNil(try body(1)["response_format"])
        XCTAssertEqual(try body(1)["max_tokens"] as? Int, 256)
    }

    func testReasoningModelRejectionsSwitchTokensAndDropTemperatureThenStick() throws {
        let tokensError = try JSONSerialization.data(withJSONObject: ["error": ["message": "Unsupported parameter: 'max_tokens' is not supported with this model. Use 'max_completion_tokens' instead."]])
        let temperatureError = try JSONSerialization.data(withJSONObject: ["error": ["message": "Unsupported value: 'temperature' does not support 0 with this model."]])
        let reasoning = provider(baseURL: URL(string: "https://api.openai.com/v1")!)
        AnthropicStubProtocol.status = 400
        AnthropicStubProtocol.responseBody = tokensError
        XCTAssertThrowsError(try reasoning.generate(request: request()))
        XCTAssertNil(try body(0)["max_completion_tokens"])
        XCTAssertEqual(try body(1)["max_completion_tokens"] as? Int, 256)
        XCTAssertNil(try body(1)["max_tokens"])
        AnthropicStubProtocol.responseBody = temperatureError
        AnthropicStubProtocol.capturedBodies = []
        XCTAssertThrowsError(try reasoning.generate(request: request()))
        XCTAssertEqual(try body(0)["max_completion_tokens"] as? Int, 256, "the earlier adaptation is remembered")
        XCTAssertNil(try body(1)["temperature"])
    }

    func testRetriesStopAfterEverySettingIsAdapted() {
        AnthropicStubProtocol.status = 400
        AnthropicStubProtocol.responseBody = Data("max_tokens temperature".utf8)
        XCTAssertThrowsError(try provider().generate(request: request()))
        XCTAssertEqual(AnthropicStubProtocol.capturedBodies.count, 4)
    }

    func testOpenAIStartsWithModernSettingsAndLowestReasoningEffort() throws {
        let openAI = OpenAICompatibleProvider(baseURL: OpenAICompatibleProvider.openAIURL, model: "gpt-5-mini", credentialId: "server-1",
                                              credentials: credentials, openAI: true, configuration: configuration)
        _ = try openAI.generate(request: request())
        let sent = try body()
        XCTAssertEqual(sent["max_completion_tokens"] as? Int, 256)
        XCTAssertNil(sent["max_tokens"])
        XCTAssertNil(sent["temperature"])
        XCTAssertEqual(sent["reasoning_effort"] as? String, "none")
    }

    func testRefusedEffortStepsUpThenStopsBeingSent() throws {
        let openAI = OpenAICompatibleProvider(baseURL: OpenAICompatibleProvider.openAIURL, model: "gpt-x", credentialId: "server-1",
                                              credentials: credentials, openAI: true, configuration: configuration)
        AnthropicStubProtocol.status = 400
        AnthropicStubProtocol.responseBody = Data(#"{"error":{"message":"Unsupported value: 'reasoning_effort' does not support this value."}}"#.utf8)
        XCTAssertThrowsError(try openAI.generate(request: request()))
        let efforts = try (0..<AnthropicStubProtocol.capturedBodies.count).map { try body($0)["reasoning_effort"] as? String }
        XCTAssertEqual(Array(efforts.prefix(4)), ["none", "minimal", "low", nil])
    }

    func testGeneralServersSendNoReasoningEffort() throws {
        _ = try provider().generate(request: request())
        XCTAssertNil(try body()["reasoning_effort"])
    }

    func testOpenAIModelListKeepsOnlyChatModels() {
        let ids = ["gpt-5-mini", "gpt-4o-audio-preview", "text-embedding-3-small", "o3", "dall-e-3", "gpt-4o-realtime-preview", "whisper-1", "o4-mini", "omni-moderation-latest"]
        XCTAssertEqual(OpenAICompatibleProvider.chatModels(ids), ["gpt-5-mini", "o3", "o4-mini"])
    }

    func testRemotePlainHttpIsRefusedWithoutSending() {
        XCTAssertThrowsError(try provider(baseURL: URL(string: "http://example.com/v1")!).generate(request: request())) {
            XCTAssertEqual($0 as? ProviderError, .ConsentRequired)
        }
        XCTAssertTrue(AnthropicStubProtocol.captured.isEmpty)
    }

    func testErrorsMap() throws {
        for (status, expected) in [(401, ProviderError.CredentialUnavailable), (404, .Unavailable), (503, .Unavailable)] {
            AnthropicStubProtocol.status = status
            XCTAssertThrowsError(try provider().generate(request: request())) { XCTAssertEqual($0 as? ProviderError, expected) }
        }
        AnthropicStubProtocol.status = 200
        AnthropicStubProtocol.responseBody = Self.reply(content: "{\"sugg", finish: "length")
        XCTAssertThrowsError(try provider().generate(request: request())) { XCTAssertEqual($0 as? ProviderError, .Unavailable) }
    }

    func testModelListingAndTest() async {
        AnthropicStubProtocol.responseBody = try! JSONSerialization.data(withJSONObject: ["data": [["id": "qwen3:8b"], ["id": "llama3.2"]]])
        let models = await OpenAICompatibleProvider.models(baseURL: base, key: nil, configuration: configuration)
        XCTAssertEqual(models, ["llama3.2", "qwen3:8b"])
        XCTAssertEqual(AnthropicStubProtocol.captured.first?.url?.absoluteString, "http://localhost:11434/v1/models")
        AnthropicStubProtocol.status = 404
        let result = await OpenAICompatibleProvider.test(baseURL: base, model: "missing", key: nil, configuration: configuration)
        XCTAssertEqual(result, .modelNotFound)
    }
}
