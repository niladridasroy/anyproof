import XCTest

@testable import AnyProofKit

final class LatencyRecordTests: XCTestCase {
    func testLineHoldsNumbersOnly() {
        let record = LatencyRecord(revision: 7, editToRedMs: 120, editToAIMs: nil, providerMs: 900, sentencesSent: 2, sentencesReused: 0)
        XCTAssertEqual(record.line, "rev=7 edit_to_red_ms=120 edit_to_ai_ms=-1 provider_ms=900 sent=2 reused=0")
    }
}
