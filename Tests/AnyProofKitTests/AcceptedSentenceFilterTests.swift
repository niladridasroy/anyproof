import XCTest
import WaCore
@testable import AnyProofKit

final class AcceptedSentenceFilterTests: XCTestCase {
    private let accepted: Set<String> = ["The main concern seems to be obstruction."]

    private func rewrite(of original: String) -> Diagnostic {
        let length = UInt32((original as NSString).length)
        return Diagnostic(utf16Start: 0, utf16End: length, original: original, kind: "ai.word_choice", message: "m",
                          edits: [TextEdit(utf16Start: 0, utf16End: length, original: original, replacement: "Other.")], ruleId: nil)
    }

    func testDropsASuggestionOnAnAcceptedSentence() {
        XCTAssertTrue(AcceptedSentenceFilter.withoutAccepted([rewrite(of: "The main concern seems to be obstruction.")],
                                                             accepted: accepted).isEmpty)
    }

    func testKeepsASuggestionOnAnEditedSentence() {
        XCTAssertEqual(AcceptedSentenceFilter.withoutAccepted([rewrite(of: "The main concern seems to be an obstruction.")],
                                                              accepted: accepted).count, 1)
    }

    func testMatchesIgnoringSurroundingWhitespace() {
        XCTAssertTrue(AcceptedSentenceFilter.withoutAccepted([rewrite(of: "The main concern seems to be obstruction. \n")],
                                                             accepted: accepted).isEmpty)
    }

    func testARewriteThatSplitsIntoSentencesCoversEachOne() {
        let split: Set<String> = ["I went home. We ate pizza."]
        XCTAssertTrue(AcceptedSentenceFilter.withoutAccepted([rewrite(of: "I went home."), rewrite(of: "We ate pizza.")],
                                                             accepted: split).isEmpty)
    }

    func testOtherSentencesAreKept() {
        let kept = AcceptedSentenceFilter.withoutAccepted([rewrite(of: "The main concern seems to be obstruction."),
                                                           rewrite(of: "Its a nice day.")], accepted: accepted)
        XCTAssertEqual(kept.map(\.original), ["Its a nice day."])
    }
}
