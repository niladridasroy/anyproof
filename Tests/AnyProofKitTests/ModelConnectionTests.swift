import XCTest

@testable import AnyProofKit

final class ModelConnectionTests: XCTestCase {
    func testURLPolicyAllowsHttpsAnywhereAndHttpOnlyLocally() {
        XCTAssertNil(ConnectionURLPolicy.problem("https://pod-1234.proxy.runpod.net/v1"))
        XCTAssertNil(ConnectionURLPolicy.problem("http://localhost:11434/v1"))
        XCTAssertNil(ConnectionURLPolicy.problem("http://127.0.0.1:8080/v1"))
        XCTAssertNil(ConnectionURLPolicy.problem("http://192.168.1.20:1234/v1"))
        XCTAssertNil(ConnectionURLPolicy.problem("http://10.0.0.5/v1"))
        XCTAssertNil(ConnectionURLPolicy.problem("http://172.20.0.2/v1"))
        XCTAssertNil(ConnectionURLPolicy.problem("http://studio.local:11434/v1"))
        XCTAssertNotNil(ConnectionURLPolicy.problem("http://example.com/v1"))
        XCTAssertNotNil(ConnectionURLPolicy.problem("http://172.40.0.2/v1"))
        XCTAssertNotNil(ConnectionURLPolicy.problem("ftp://localhost/v1"))
        XCTAssertNotNil(ConnectionURLPolicy.problem("localhost:11434"))
        XCTAssertNotNil(ConnectionURLPolicy.problem("https://"))
    }

    func testDefaultClaudeConnectionUsesTheExistingKeychainAccount() {
        XCTAssertEqual(ModelConnection.claude.id, AnthropicProvider.providerName)
        XCTAssertEqual(ModelConnection.claude.model, AnthropicProvider.defaultModel)
    }

    func testOpenAIConnectionNeedsModelAndAllowedURL() {
        var connection = ModelConnection.server()
        XCTAssertEqual(connection.baseURL, "http://localhost:11434/v1")
        XCTAssertFalse(connection.isConfigured)
        connection.model = "llama3.2"
        XCTAssertTrue(connection.isConfigured)
        connection.baseURL = "http://example.com/v1"
        XCTAssertFalse(connection.isConfigured)
    }

    func testActivePrefersStoredThenClaudeThenApple() {
        let server = ModelConnection(id: "s", kind: .openAICompatible, name: "S", baseURL: "https://x.dev/v1", model: "m")
        let all = ModelConnection.builtIns + [server]
        XCTAssertEqual(ModelConnection.active(storedId: "s", in: all, isUsable: { _ in true })?.id, "s")
        XCTAssertEqual(ModelConnection.active(storedId: "s", in: all, isUsable: { $0.id != "s" })?.id, "anthropic")
        XCTAssertEqual(ModelConnection.active(storedId: nil, in: all, isUsable: { $0.kind == .apple })?.id, "apple")
        XCTAssertNil(ModelConnection.active(storedId: "s", in: all, isUsable: { _ in false }))
    }

    func testConnectionsSavedBeforePromptCachingStillLoad() throws {
        let old = #"[{"id":"anthropic","kind":"claude","name":"Claude","baseURL":"","model":"claude-haiku-5-5"}]"#
        let decoded = try JSONDecoder().decode([ModelConnection].self, from: Data(old.utf8))
        XCTAssertEqual(decoded.first?.model, "claude-haiku-5-5")
        XCTAssertEqual(decoded.first?.promptCaching, false)
    }

    func testConnectionsRoundTripThroughJSON() throws {
        let saved = ModelConnection.builtIns + [ModelConnection(id: "x", kind: .openAICompatible, name: "Pod", baseURL: "https://p/v1", model: "q"),
                                              ModelConnection(id: "c2", kind: .claude, name: "C", model: "m", promptCaching: true)]
        let decoded = try JSONDecoder().decode([ModelConnection].self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(decoded, saved)
    }
}
