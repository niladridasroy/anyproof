import ApplicationServices
import XCTest

@testable import AnyProofKit

final class FocusTrackerTests: XCTestCase {
    func testSameElementComparesByAccessibilityIdentity() {
        let one = AXUIElementCreateApplication(101)
        XCTAssertTrue(FocusTracker.sameElement(one, AXUIElementCreateApplication(101)))
        XCTAssertFalse(FocusTracker.sameElement(one, AXUIElementCreateApplication(102)))
        XCTAssertTrue(FocusTracker.sameElement(nil, nil))
        XCTAssertFalse(FocusTracker.sameElement(one, nil))
        XCTAssertFalse(FocusTracker.sameElement(nil, one))
    }

    func testRefocusDoesNothingBeforeStart() {
        let tracker = FocusTracker(pid: 101)
        var events = 0
        tracker.onEvent = { _ in events += 1 }
        XCTAssertFalse(tracker.refocusIfChanged())
        XCTAssertEqual(events, 0)
    }
}
