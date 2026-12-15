import Foundation
import XCTest
@testable import AnyProofKit
import WaCore

final class AnthropicStubProtocol: URLProtocol {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var responseBody = Data()
    nonisolated(unsafe) static var captured: [URLRequest] = []
    nonisolated(unsafe) static var capturedBodies: [Data] = []
    /// Replies used first, one per request, before falling back to `status` and `responseBody`.
    nonisolated(unsafe) static var queue: [(Int, Data)] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.captured.append(request)
        Self.capturedBodies.append(request.httpBodyStream.map(Self.drain) ?? request.httpBody ?? Data())
        let (status, body) = Self.queue.isEmpty ? (Self.status, Self.responseBody) : Self.queue.removeFirst()
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func drain(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

final class AnthropicProviderTests: XCTestCase {
    private let service = "io.github.anyproof.AnyProof.tests.anthropic"
    private var credentials: KeychainCredentialSource!
    private var configuration: URLSessionConfiguration!

    override func setUp() {
        credentials = KeychainCredentialSource(service: service)
        credentials.remove(providerId: AnthropicProvider.providerName)
        configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AnthropicStubProtocol.self]
        AnthropicStubProtocol.status = 200
        AnthropicStubProtocol.captured = []
        AnthropicStubProtocol.capturedBodies = []
        AnthropicStubProtocol.queue = []
        AnthropicStubProtocol.responseBody = Self.reply(text: #"{"suggestions":[]}"#)
    }

    override func tearDown() {
        credentials.remove(providerId: AnthropicProvider.providerName)
    }

    private static func reply(text: String, stopReason: String = "end_turn") -> Data {
        let body: [String: Any] = [
            "content": [["type": "text", "text": text]], "stop_reason": stopReason,
            "usage": ["input_tokens": 11, "output_tokens": 7],
        ]
        return try! JSONSerialization.data(withJSONObject: body)
    }

    private func request(sentences: [String] = ["Their here."]) -> AssistRequest {
        AssistRequest(correlation: AssistCorrelation(fieldId: "t", revision: 1, requestId: 1), task: .sentenceSuggest,
                      instructions: "Fix the sentences.",
                      sentences: sentences.enumerated().map { AssistSentence(sentenceId: UInt32($0.offset), text: $0.element) },
                      maxOutputTokens: 256)
    }

    private func provider(instruction: String? = nil) -> AnthropicProvider {
        AnthropicProvider(credentials: credentials, instruction: instruction, configuration: configuration)
    }

    private func sentBody() throws -> [String: Any] {
        let data = try XCTUnwrap(AnthropicStubProtocol.capturedBodies.first)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testRequestCarriesHeadersModelAndSystemPrompt() throws {
        try credentials.store("sk-test-1", providerId: AnthropicProvider.providerName)
        _ = try provider().generate(request: request())
        let sent = try XCTUnwrap(AnthropicStubProtocol.captured.first)
        XCTAssertEqual(sent.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "x-api-key"), "sk-test-1")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "anthropic-version"), "2026-10-21")
        let body = try sentBody()
        XCTAssertEqual(body["model"] as? String, "claude-haiku-5-5")
        XCTAssertEqual(body["system"] as? String, "Fix the sentences.")
        XCTAssertEqual(body["max_tokens"] as? Int, 256)
        XCTAssertEqual((body["thinking"] as? [String: Any])?["type"] as? String, "disabled")
        let output = body["output_config"] as? [String: Any]
        XCTAssertEqual(output?["effort"] as? String, "low")
        XCTAssertEqual((output?["format"] as? [String: Any])?["type"] as? String, "json_schema")
    }

    func testToneInstructionIsAppendedToCoreInstructions() throws {
        try credentials.store("sk-test-1", providerId: AnthropicProvider.providerName)
        _ = try provider(instruction: "Write this more formally").generate(request: request())
        let system = try XCTUnwrap(try sentBody()["system"] as? String)
        XCTAssertTrue(system.contains("Fix the sentences."))
        XCTAssertTrue(system.contains("Write this more formally"))
    }

    func testRewritesMapToSentenceIds() throws {
        try credentials.store("sk-test-1", providerId: AnthropicProvider.providerName)
        AnthropicStubProtocol.responseBody = Self.reply(
            text: #"{"suggestions":[{"sentence":1,"rewrite":"They're here.","category":"fluency"}]}"#)
        let response = try provider().generate(request: request(sentences: ["Fine.", "Their here."]))
        XCTAssertEqual(response.model, "claude-haiku-5-5")
        XCTAssertEqual(response.inputTokens, 11)
        XCTAssertEqual(response.outputTokens, 7)
        XCTAssertEqual(response.items.count, 2)
        XCTAssertNil(response.items[0].rewrite)
        XCTAssertEqual(response.items[1].rewrite, "They're here.")
    }

    func testContextSentencesGetNoItem() throws {
        try credentials.store("sk-test-1", providerId: AnthropicProvider.providerName)
        AnthropicStubProtocol.responseBody = Self.reply(
            text: #"{"suggestions":[{"sentence":0,"rewrite":"They're here.","category":"fluency"}]}"#)
        var checked = request(sentences: ["Their here."])
        checked.sentences.insert(AssistSentence(sentenceId: 0, text: "Hi all.", isContext: true), at: 0)
        let response = try provider().generate(request: checked)
        XCTAssertEqual(response.items.map(\.sentenceId), [0])
        XCTAssertEqual(response.items[0].rewrite, "They're here.")
    }

    func testUnauthorizedMapsToCredentialUnavailable() throws {
        try credentials.store("sk-test-1", providerId: AnthropicProvider.providerName)
        AnthropicStubProtocol.status = 401
        XCTAssertThrowsError(try provider().generate(request: request())) {
            XCTAssertEqual($0 as? ProviderError, .CredentialUnavailable)
        }
    }

    func testMissingKeyMapsToCredentialUnavailable() {
        XCTAssertThrowsError(try provider().generate(request: request())) {
            XCTAssertEqual($0 as? ProviderError, .CredentialUnavailable)
        }
        XCTAssertTrue(AnthropicStubProtocol.captured.isEmpty)
    }

    func testOverloadedMapsToUnavailable() throws {
        try credentials.store("sk-test-1", providerId: AnthropicProvider.providerName)
        AnthropicStubProtocol.status = 529
        XCTAssertThrowsError(try provider().generate(request: request())) {
            XCTAssertEqual($0 as? ProviderError, .Unavailable)
        }
    }

    func testBadJSONIsSchemaViolation() throws {
        try credentials.store("sk-test-1", providerId: AnthropicProvider.providerName)
        AnthropicStubProtocol.responseBody = Self.reply(text: "not json")
        XCTAssertThrowsError(try provider().generate(request: request())) {
            XCTAssertEqual($0 as? ProviderError, .SchemaViolation)
        }
    }

    func testMaxTokensMapsToUnavailable() throws {
        try credentials.store("sk-test-1", providerId: AnthropicProvider.providerName)
        AnthropicStubProtocol.responseBody = Self.reply(text: #"{"suggestions":[{"sentence":0"#, stopReason: "max_tokens")
        XCTAssertThrowsError(try provider().generate(request: request())) {
            XCTAssertEqual($0 as? ProviderError, .Unavailable)
        }
    }

    func testRefusalMapsToRefused() throws {
        try credentials.store("sk-test-1", providerId: AnthropicProvider.providerName)
        AnthropicStubProtocol.responseBody = Self.reply(text: "", stopReason: "refusal")
        XCTAssertThrowsError(try provider().generate(request: request())) {
            XCTAssertEqual($0 as? ProviderError, .Refused)
        }
    }

    func testChosenModelAndConnectionKeyAreUsed() throws {
        try credentials.store("sk-conn-2", providerId: "conn-2")
        let chosen = AnthropicProvider(model: "claude-sonnet-5-5", credentialId: "conn-2", credentials: credentials, configuration: configuration)
        defer { credentials.remove(providerId: "conn-2") }
        let response = try chosen.generate(request: request())
        XCTAssertEqual(try sentBody()["model"] as? String, "claude-sonnet-5-5")
        XCTAssertEqual(AnthropicStubProtocol.captured.first?.value(forHTTPHeaderField: "x-api-key"), "sk-conn-2")
        XCTAssertEqual(response.model, "claude-sonnet-5-5")
    }

    func testPromptCachingMarksTheInstructions() throws {
        try credentials.store("sk-test-1", providerId: AnthropicProvider.providerName)
        let cached = AnthropicProvider(credentials: credentials, instruction: "Be formal.", promptCaching: true, configuration: configuration)
        _ = try cached.generate(request: request())
        let blocks = try XCTUnwrap(try sentBody()["system"] as? [[String: Any]])
        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual(blocks[0]["text"] as? String, "Fix the sentences. Rewrite goal: Be formal.")
        XCTAssertEqual((blocks[0]["cache_control"] as? [String: Any])?["type"] as? String, "ephemeral")
    }

    private func rejection(_ message: String) -> Data {
        try! JSONSerialization.data(withJSONObject: ["type": "error", "error": ["type": "invalid_request_error", "message": message]])
    }

    private func bodies() throws -> [[String: Any]] {
        try AnthropicStubProtocol.capturedBodies.map { try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? [String: Any]) }
    }

    func testSonnetStyleRejectionSwitchesToBetweenToolsAndIsRemembered() throws {
        try credentials.store("sk-test-1", providerId: AnthropicProvider.providerName)
        let sonnet = AnthropicProvider(model: "claude-sonnet-5-5", credentials: credentials, configuration: configuration)
        AnthropicStubProtocol.queue = [(400, rejection(#"To turn thinking off on this model, send "thinking": {"type": "between_tools"} instead of {"type": "disabled"}."#))]
        _ = try sonnet.generate(request: request())
        let sent = try bodies()
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual((sent[0]["thinking"] as? [String: Any])?["type"] as? String, "disabled")
        XCTAssertEqual((sent[1]["thinking"] as? [String: Any])?["type"] as? String, "between_tools")
        AnthropicStubProtocol.capturedBodies = []
        _ = try sonnet.generate(request: request())
        XCTAssertEqual(AnthropicStubProtocol.capturedBodies.count, 1)
        XCTAssertEqual((try bodies()[0]["thinking"] as? [String: Any])?["type"] as? String, "between_tools")
    }

    func testModelThatCannotTurnThinkingOffGetsNoThinkingFieldAndMoreRoom() throws {
        try credentials.store("sk-test-1", providerId: AnthropicProvider.providerName)
        let opus = AnthropicProvider(model: "claude-opus-5-5", credentials: credentials, configuration: configuration)
        AnthropicStubProtocol.status = 400
        AnthropicStubProtocol.responseBody = rejection(#""thinking.type.disabled" is not supported for this model. Use "thinking.type.adaptive" and "output_config.effort" to control thinking behavior."#)
        XCTAssertThrowsError(try opus.generate(request: request()))
        let second = try bodies()[1]
        XCTAssertNil(second["thinking"])
        XCTAssertEqual(second["max_tokens"] as? Int, 4_096)
        XCTAssertEqual((second["output_config"] as? [String: Any])?["effort"] as? String, "low")
    }

    func testModelWithoutEffortStopsGettingIt() throws {
        let adapted = AnthropicProvider.adapted(.init(), toRejection: rejection("output_config.effort: Extra inputs are not permitted"))
        XCTAssertEqual(adapted, AnthropicProvider.Adaptations(thinking: .disabled, sendEffort: false))
        XCTAssertNil(AnthropicProvider.adapted(.init(thinking: .modelDefault, sendEffort: false), toRejection: rejection("something else")))
    }

    func testModelListingReadsIds() async {
        AnthropicStubProtocol.responseBody = try! JSONSerialization.data(withJSONObject: ["data": [["id": "claude-sonnet-5-5"], ["id": "claude-haiku-5-5"]]])
        let models = await AnthropicProvider.models(key: "sk-test-1", configuration: configuration)
        XCTAssertEqual(models, ["claude-haiku-5-5", "claude-sonnet-5-5"])
        XCTAssertEqual(AnthropicStubProtocol.captured.first?.url?.absoluteString, "https://api.anthropic.com/v1/models?limit=100")
        XCTAssertEqual(AnthropicStubProtocol.captured.first?.httpMethod, "GET")
    }

    func testKeyIsTrimmed() {
        XCTAssertEqual(AnthropicProvider.normalized("  sk-test-1\n"), "sk-test-1")
    }

    func testKeyTestResults() async {
        for (status, expected) in [(200, ConnectionTest.works), (401, .invalidKey), (404, .modelNotFound), (429, .rateLimited), (500, .failed)] {
            AnthropicStubProtocol.status = status
            let result = await AnthropicProvider.test(key: "sk-test-1", configuration: configuration)
            XCTAssertEqual(result, expected)
        }
        let body = try? XCTUnwrap(JSONSerialization.jsonObject(with: AnthropicStubProtocol.capturedBodies[0]) as? [String: Any])
        XCTAssertEqual(body?["max_tokens"] as? Int, 64)
        XCTAssertEqual((body?["thinking"] as? [String: Any])?["type"] as? String, "disabled")
        XCTAssertNil((body?["output_config"] as? [String: Any])?["format"])
    }
}
