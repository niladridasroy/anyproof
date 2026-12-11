import XCTest

@testable import AnyProofKit

final class MinimalReplacementTests: XCTestCase {
    private func narrowed(_ original: String, _ replacement: String, at location: Int = 10)
        -> (location: Int, length: Int, original: String, replacement: String) {
        let result = MinimalReplacement.narrowed(range: CFRange(location: location, length: original.utf16.count),
                                                 original: original, replacement: replacement)
        return (result.range.location, result.range.length, result.original, result.replacement)
    }

    func testWholeLineRewriteNoLongerReachesTheLineEnd() {
        let result = narrowed("i think this are wrong", "I think this is wrong")
        XCTAssertEqual(result.original, "i think this are")
        XCTAssertEqual(result.replacement, "I think this is")
        XCTAssertEqual(result.location, 10)
        XCTAssertEqual(result.length, 16)
    }

    func testMiddleWordChangeKeepsBothEnds() {
        let result = narrowed("We shipped teh build.", "We shipped the build.")
        XCTAssertEqual(result.original, "eh")
        XCTAssertEqual(result.replacement, "he")
        XCTAssertEqual(result.location, 10 + 12)
    }

    func testInsertionBecomesAnEmptySelection() {
        let result = narrowed("Thanks", "Thanks.")
        XCTAssertEqual(result.original, "")
        XCTAssertEqual(result.replacement, ".")
        XCTAssertEqual(result.location, 16)
        XCTAssertEqual(result.length, 0)
    }

    func testDeletionKeepsAnEmptyReplacement() {
        let result = narrowed("the the cat", "the cat")
        XCTAssertEqual(result.replacement, "")
        XCTAssertEqual(result.length, 4)
        XCTAssertEqual(result.original.count, 4)
    }

    func testEmojiAndAccentsCountInUTF16() {
        let result = narrowed("🎉 café ok", "🎉 cafe ok", at: 0)
        XCTAssertEqual(result.location, 6)
        XCTAssertEqual(result.original, "é")
        XCTAssertEqual(result.length, 1)
    }

    func testResultRebuildsTheReplacement() {
        let original = "Please check it and let me now", replacement = "Please check it and let me know"
        let field = "Hi.\n" + original + "\nBye"
        let result = MinimalReplacement.narrowed(range: CFRange(location: 4, length: original.utf16.count),
                                                 original: original, replacement: replacement)
        let rebuilt = (field as NSString).replacingCharacters(in: NSRange(location: result.range.location, length: result.range.length),
                                                              with: result.replacement)
        XCTAssertEqual(rebuilt, "Hi.\n" + replacement + "\nBye")
    }
}
