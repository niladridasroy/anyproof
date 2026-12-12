import XCTest

@testable import AnyProofKit

final class IssueReportTests: XCTestCase {
    func testQueryKeepsPlusAmpersandAndLineBreaks() throws {
        let url = try XCTUnwrap(IssueReport.url(title: "C++ & you", body: "a+b=c\n#1"))
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.first { $0.name == "title" }?.value, "C++ & you")
        XCTAssertEqual(items.first { $0.name == "body" }?.value, "a+b=c\n#1")
        XCTAssertFalse(url.absoluteString.contains("+"))
    }

    func testSuggestionBodyQuotesEveryLineAndCapsLongSentences() {
        let body = IssueReport.suggestionBody(sentence: "First line\nsecond line", underlined: "teh", suggested: "the",
                                              explanation: "Spelling", source: "Grammar rule SpellCheck", app: "Notes",
                                              environment: "AnyProof 0.1.1, macOS 15.0.0")
        XCTAssertTrue(body.contains("> First line\n> second line"))
        XCTAssertTrue(body.contains("\u{201C}teh\u{201D}"))
        let long = IssueReport.suggestionBody(sentence: String(repeating: "a", count: 5_000), underlined: "", suggested: "",
                                              explanation: "", source: "", app: "", environment: "")
        XCTAssertLessThan(long.count, 1_500)
    }
}
