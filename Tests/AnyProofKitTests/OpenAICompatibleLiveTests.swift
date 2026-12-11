import Foundation
import XCTest
@testable import AnyProofKit
import WaCore

/// Runs the real provider against a live OpenAI-compatible server; skipped unless LIVE_OPENAI_MODEL is set, e.g.
/// `LIVE_OPENAI_MODEL=qwen2.5:1.5b swift test --filter OpenAICompatibleLiveTests` with Ollama running.
final class OpenAICompatibleLiveTests: XCTestCase {
    private var model: String!
    private var base: URL!

    override func setUpWithError() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let liveModel = environment["LIVE_OPENAI_MODEL"] else { throw XCTSkip("set LIVE_OPENAI_MODEL to run") }
        model = liveModel
        base = URL(string: environment["LIVE_OPENAI_URL"] ?? ModelConnection.ollamaURL)!
    }

    func testListsTestsAndRewritesThroughTheRealServer() async throws {
        let models = await OpenAICompatibleProvider.models(baseURL: base, key: nil)
        XCTAssertTrue(models?.contains(model) == true, "listed: \(models ?? [])")
        let test = await OpenAICompatibleProvider.test(baseURL: base, model: model, key: nil)
        XCTAssertEqual(test, .works)
        let missing = await OpenAICompatibleProvider.test(baseURL: base, model: "no-such-model-xyz", key: nil)
        XCTAssertEqual(missing, .modelNotFound)

        let provider = OpenAICompatibleProvider(baseURL: base, model: model, credentialId: "live-none",
                                                credentials: KeychainCredentialSource(service: "io.github.anyproof.AnyProof.tests.live"))
        let sentences = ["I has went to the store yesterday.", "The weather are nice today."]
        let request = AssistRequest(correlation: AssistCorrelation(fieldId: "live", revision: 1, requestId: 1), task: .sentenceSuggest,
                                    instructions: assistInstructions(task: .sentenceSuggest),
                                    sentences: sentences.enumerated().map { AssistSentence(sentenceId: UInt32($0.offset), text: $0.element) },
                                    maxOutputTokens: 512)
        let started = Date()
        let response = try await Task.detached { try provider.generate(request: request) }.value
        let seconds = Date().timeIntervalSince(started)
        print("LIVE model=\(model!) seconds=\(String(format: "%.1f", seconds)) rewrites=\(response.items.map { $0.rewrite ?? "-" })")
        XCTAssertEqual(response.items.count, sentences.count)
        XCTAssertTrue(response.items.contains { $0.rewrite != nil }, "expected at least one correction")
    }
}
