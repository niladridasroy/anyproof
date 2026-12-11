import XCTest
@testable import AnyProofKit

final class TokenLikeWordFilterTests: XCTestCase {
    func testTokensAreRecognisedButLongWordsAreNot() {
        XCTAssertTrue(TokenLikeWordFilter.containsTokenLikeWord("use sk-test-usr-9fQ2xLm0_a7ZpKe4WbT1vNq8Rj3 here"))
        XCTAssertTrue(TokenLikeWordFilter.containsTokenLikeWord("commit 4f9a2c1e8b7d6a5f"))
        XCTAssertFalse(TokenLikeWordFilter.containsTokenLikeWord("internationalisation is uncharacteristically hard"))
        XCTAssertFalse(TokenLikeWordFilter.containsTokenLikeWord("Their going to the meeting at 10."))
    }
}
