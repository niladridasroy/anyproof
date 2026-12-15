import XCTest
import WaCore
@testable import AnyProofKit

final class OpenCardHoldTests: XCTestCase {
    private func diagnostic(_ start: UInt32, _ end: UInt32) -> Diagnostic {
        Diagnostic(utf16Start: start, utf16End: end, original: "x", kind: "ai.word_choice", message: "m",
                   edits: [TextEdit(utf16Start: start, utf16End: end, original: "x", replacement: "y")], ruleId: nil)
    }

    func testAIFixOverlappingTheOpenGrammarFixIsHeld() {
        let held = OpenCardHold.ai([diagnostic(5, 20)], heldFor: [diagnostic(10, 15)])
        XCTAssertTrue(held.isEmpty)
    }

    func testAIFixElsewhereIsShown() {
        let shown = OpenCardHold.ai([diagnostic(30, 40), diagnostic(0, 10)], heldFor: [diagnostic(10, 15)])
        XCTAssertEqual(shown.count, 2)
    }

    func testNothingIsHeldWithoutAnOpenGrammarFix() {
        XCTAssertEqual(OpenCardHold.ai([diagnostic(5, 20)], heldFor: []).count, 1)
    }

    func testAIFixesOverlappingAnyListedGrammarFixAreHeld() {
        let shown = OpenCardHold.ai([diagnostic(0, 10), diagnostic(20, 30), diagnostic(40, 50)],
                                    heldFor: [diagnostic(2, 4), diagnostic(45, 48)])
        XCTAssertEqual(shown.map(\.utf16Start), [20])
    }
}
