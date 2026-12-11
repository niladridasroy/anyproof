import XCTest
@testable import AnyProofKit

final class KeychainHasCredentialTests: XCTestCase {
    private let service = "io.github.anyproof.AnyProof.tests.has-credential"
    private let providerId = "anthropic"

    override func tearDown() {
        KeychainCredentialSource(service: service).remove(providerId: providerId)
    }

    func testHasCredentialFollowsStoreAndRemove() throws {
        let credentials = KeychainCredentialSource(service: service)
        credentials.remove(providerId: providerId)
        XCTAssertFalse(credentials.hasCredential(providerId: providerId))
        try credentials.store("sk-test-1", providerId: providerId)
        XCTAssertTrue(credentials.hasCredential(providerId: providerId))
        credentials.remove(providerId: providerId)
        XCTAssertFalse(credentials.hasCredential(providerId: providerId))
    }
}
