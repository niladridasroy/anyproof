import XCTest
import WaCore
@testable import AnyProofKit

final class NameSpellingFilterTests: XCTestCase {
    private func spelling(_ original: String, _ replacement: String, kind: String = "Spelling") -> Diagnostic {
        Diagnostic(utf16Start: 0, utf16End: UInt32(original.utf16.count), original: original, kind: kind, message: "m",
                   edits: [TextEdit(utf16Start: 0, utf16End: UInt32(original.utf16.count), original: original, replacement: replacement)],
                   ruleId: "harper.x")
    }

    func testCapitalisedNamesAreNotSpellCorrected() {
        let kept = NameSpellingFilter.withoutNameSpellings([
            spelling("Sanjay", "Sandy"), spelling("Rahul", "Raoul"), spelling("recieve", "receive"),
            spelling("Their", "They're", kind: "Grammar"),
        ])
        XCTAssertEqual(kept.map(\.original), ["recieve", "Their"])
    }
}
