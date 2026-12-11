import XCTest
@testable import AnyProofKit

final class WordDiffTests: XCTestCase {
    func testChangedWordsAreStruckThenReplacedInPlace() {
        XCTAssertEqual(WordDiff.parts(from: "Their going to the park.", to: "They're going to the park."),
                       [.removed("Their"), .added("They're"), .same(" going to the park.")])
        XCTAssertEqual(WordDiff.parts(from: "Me and him went home.", to: "He and I went home."),
                       [.removed("Me"), .added("He"), .same(" and "), .removed("him"), .added("I"), .same(" went home.")])
    }

    func testInsertionsAndDeletions() {
        XCTAssertEqual(WordDiff.parts(from: "I went store.", to: "I went to the store."),
                       [.same("I went "), .added("to the "), .same("store.")])
        XCTAssertEqual(WordDiff.parts(from: "It is very very good.", to: "It is very good."),
                       [.same("It is very "), .removed("very "), .same("good.")])
    }

    func testUnchangedSentenceIsOnePart() {
        XCTAssertEqual(WordDiff.parts(from: "Fine.", to: "Fine."), [.same("Fine.")])
    }
}
