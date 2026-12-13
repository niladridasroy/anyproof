import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import AnyProofKit
import WaCore

final class LineFragmentsTests: XCTestCase {
    func testMergesCharactersOnSameLineAndSplitsLines() {
        let chars = [
            CGRect(x: 10, y: 0, width: 8, height: 18), CGRect(x: 18, y: 0, width: 8, height: 18),
            CGRect(x: 0, y: 20, width: 8, height: 18), CGRect(x: 8, y: 20, width: 8, height: 18),
        ]
        let lines = LineFragments.mergeByLine(chars)
        XCTAssertEqual(lines, [CGRect(x: 10, y: 0, width: 16, height: 18), CGRect(x: 0, y: 20, width: 16, height: 18)])
    }

    func testSingleLineRangeUsesWholeRect() {
        let outcome = LineFragments.split(CFRange(location: 0, length: 3)) { range in
            .success(CGRect(x: Double(range.location) * 8, y: 0, width: Double(range.length) * 8, height: 18))
        }
        guard case .rects(let rects) = outcome else { return XCTFail("expected rects") }
        XCTAssertEqual(rects, [CGRect(x: 0, y: 0, width: 24, height: 18)])
    }

    func testUnsupportedPropagatesCode() {
        let outcome = LineFragments.split(CFRange(location: 0, length: 3)) { _ in .failure(StrategyError("ax_error_-25205")) }
        guard case .unsupported(let code) = outcome else { return XCTFail("expected unsupported") }
        XCTAssertEqual(code, "ax_error_-25205")
    }
}

final class KeySynthTests: XCTestCase {
    func testMessagingAppsCannotSubmit() {
        for bundle in KeySynth.messagingBundles {
            let keys = KeySynth(targetBundleID: bundle)
            XCTAssertThrowsError(try keys.checkKey(36))
            XCTAssertThrowsError(try keys.checkKey(76))
            XCTAssertThrowsError(try keys.checkText("line\nbreak"))
            XCTAssertThrowsError(try keys.checkText("crlf\r\n"))
            XCTAssertNoThrow(try keys.checkText("plain text 👍🏽 e\u{0301} \u{65E5}"))
            XCTAssertNoThrow(try keys.checkKey(51))
            XCTAssertThrowsError(try keys.checkKey(52))
            for submitting in ["\u{0003}", "\u{0085}", "\u{2028}", "\u{2029}", "\u{000B}", "tab\there"] {
                XCTAssertThrowsError(try keys.checkText(submitting))
            }
            XCTAssertThrowsError(try keys.checkKey(46, flags: .maskControl))
            XCTAssertThrowsError(try keys.checkKey(38, flags: .maskControl))
            XCTAssertNoThrow(try keys.checkKey(0, flags: .maskCommand))
        }
    }

    func testNonMessagingAppsAllowReturn() {
        XCTAssertNoThrow(try KeySynth(targetBundleID: "com.apple.TextEdit").checkKey(36))
    }
}

@MainActor
final class ReplacementTests: XCTestCase {
    let original = "aa zvkvictor bb"
    let range = CFRange(location: 3, length: 9)

    func testUndoClassification() {
        let replaced = "aa zvkbo bb"
        XCTAssertEqual(ReplaceExecutor.classifyUndo(original: original, replaced: replaced, observed: original, range: range), .restoresOriginal)
        XCTAssertEqual(ReplaceExecutor.classifyUndo(original: original, replaced: replaced, observed: replaced, range: range), .noEffect)
        XCTAssertEqual(ReplaceExecutor.classifyUndo(original: original, replaced: replaced, observed: "aa zvkvic bb", range: range), .partial)
        XCTAssertEqual(ReplaceExecutor.classifyUndo(original: original, replaced: replaced, observed: "aa zvkvictor b", range: range), .corrupts)
    }

    func testUnconfirmedReportsLengthsOnly() {
        guard case .unconfirmed(let prefix, let suffix, let delta) = ReplaceExecutor.unconfirmed(
            expected: Array("abcXYZdef".utf16), observed: Array("abcXdef".utf16)) else { return XCTFail("expected unconfirmed") }
        XCTAssertEqual(prefix, 4)
        XCTAssertEqual(suffix, 3)
        XCTAssertEqual(delta, -2)
    }

    func testOnlyPlainLayoutsAllowWrites() {
        XCTAssertFalse(InputMethodPolicy.blocksWrites(sourceType: "TISTypeKeyboardLayout"))
        XCTAssertTrue(InputMethodPolicy.blocksWrites(sourceType: "TISTypeKeyboardInputMode"))
        XCTAssertTrue(InputMethodPolicy.blocksWrites(sourceType: nil))
    }

    func testPasteboardRestoreIsByteIdenticalAcrossItemsAndTypes() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("s1b-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let saved = PasteboardContents(items: [
            [.string: Data("one".utf8), NSPasteboard.PasteboardType("local.test.bytes"): Data([0, 255, 7])],
            [.string: Data("two".utf8)],
        ])
        PasteboardGuard.restore(saved, to: pasteboard)
        XCTAssertEqual(PasteboardGuard.capture(pasteboard), saved)
        let ours = PasteboardGuard.writeReplacement("zvkbo", to: pasteboard)
        XCTAssertEqual(pasteboard.changeCount, ours)
        XCTAssertNotNil(pasteboard.data(forType: PasteboardGuard.concealedType))
        PasteboardGuard.restore(saved, to: pasteboard)
        XCTAssertEqual(PasteboardGuard.capture(pasteboard), saved)
    }
}

final class UnresolvedTextPolicyTests: XCTestCase {
    typealias Child = UnresolvedTextPolicy.InlineChild

    func testFullyCoveredValueIsResolved() {
        XCTAssertNil(UnresolvedTextPolicy.firstUnresolvedOffset(value: "one two\nthree", children: [.text("one two"), .text("three")]))
    }

    func testImagePlaceholderOfLineFeedsIsUnresolved() {
        // Slack's emoji: an AXImage between two text runs, and two line feeds in the value where it sits.
        let value = "checking\n\n zvkxray"
        let children: [Child] = [.text("checking"), .nonText, .text(" zvkxray")]
        XCTAssertEqual(UnresolvedTextPolicy.firstUnresolvedOffset(value: value, children: children), 8)
        XCTAssertTrue(UnresolvedTextPolicy.allows(rangeEnd: 8, unresolvedFrom: 8))
        XCTAssertFalse(UnresolvedTextPolicy.allows(rangeEnd: 18, unresolvedFrom: 8))
    }

    func testTextGapOrMissingChildIsUnresolved() {
        XCTAssertEqual(UnresolvedTextPolicy.firstUnresolvedOffset(value: "abc :: def", children: [.text("abc"), .text(" def")]), 3)
        XCTAssertEqual(UnresolvedTextPolicy.firstUnresolvedOffset(value: "abc def", children: [.text("abc"), .text("xyz")]), 3)
        XCTAssertEqual(UnresolvedTextPolicy.firstUnresolvedOffset(value: "abc ::", children: [.text("abc")]), 3)
    }

    func testNoTextChildrenMeansNotApplicable() {
        XCTAssertNil(UnresolvedTextPolicy.firstUnresolvedOffset(value: "native field text", children: []))
        XCTAssertNil(UnresolvedTextPolicy.firstUnresolvedOffset(value: "only an image", children: [.nonText]))
    }
}

final class ResultGateTests: XCTestCase {
    func state(revision: Int?, text: String?, frontmost: Bool = true, same: Bool = true, ime: Bool = false) -> ResultGate.HostState {
        ResultGate.HostState(targetFrontmost: frontmost, sameElement: same, currentRevision: revision, currentText: text, inputMethodActive: ime)
    }

    func testCurrentResultIsAccepted() {
        XCTAssertNil(ResultGate.check(resultRevision: 7, analysedText: "abc", host: state(revision: 7, text: "abc")))
    }

    func testStaleAndChangedResultsAreRejected() {
        XCTAssertEqual(ResultGate.check(resultRevision: 7, analysedText: "abc", host: state(revision: 8, text: "abc")), .staleRevision)
        // The app changed the text but sent no notification, so the host revision never moved.
        XCTAssertEqual(ResultGate.check(resultRevision: 7, analysedText: "abc", host: state(revision: 7, text: "abcq")), .contentChanged)
        XCTAssertEqual(ResultGate.check(resultRevision: 7, analysedText: "abc", host: state(revision: 7, text: "abc", frontmost: false)), .notFrontmost)
        XCTAssertEqual(ResultGate.check(resultRevision: 7, analysedText: "abc", host: state(revision: 7, text: "abc", same: false)), .elementChanged)
        XCTAssertEqual(ResultGate.check(resultRevision: 7, analysedText: "abc", host: state(revision: 7, text: "abc", ime: true)), .inputMethodActive)
    }
}

final class TextRepresentationAdapterTests: XCTestCase {
    let text = "Teh plan.\n\n Its a apple."

    func edit(_ start: UInt32, _ end: UInt32, _ original: String, _ replacement: String) -> TextEdit {
        TextEdit(utf16Start: start, utf16End: end, original: original, replacement: replacement)
    }

    func testValidatorRejectsMismatchSplitAndNoOpButAllowsInsertAndDelete() {
        let emoji = "a \u{1F44D} b"
        XCTAssertNil(EditRangeValidator.validate(text, start: 0, end: 3, original: "Teh", replacement: "The"))
        XCTAssertEqual(EditRangeValidator.validate(text, start: 0, end: 3, original: "The", replacement: "x"), .originalMismatch)
        XCTAssertEqual(EditRangeValidator.validate(emoji, start: 3, end: 4, original: "", replacement: "x"), .splitsSurrogatePair)
        XCTAssertEqual(EditRangeValidator.validate(text, start: 3, end: 3, original: "", replacement: ""), .emptyNoOp)
        XCTAssertEqual(EditRangeValidator.validate(text, start: 3, end: 99, original: "", replacement: "x"), .outOfBounds)
        XCTAssertNil(EditRangeValidator.validate(text, start: 3, end: 3, original: "", replacement: ","))
        XCTAssertNil(EditRangeValidator.validate(text, start: 3, end: 8, original: " plan", replacement: ""))
    }

    func testPolicyFiltersDiagnosticsAndEveryEditAtTheUnresolvedBoundary() {
        // Unresolved from offset 9 (the two-line-feed emoji placeholder). One diagnostic before it whose second
        // edit crosses it, one diagnostic after it, and one whose original does not match the snapshot.
        let before = Diagnostic(utf16Start: 0, utf16End: 3, original: "Teh", kind: "Spelling", message: "",
                                edits: [edit(0, 3, "Teh", "The"), edit(0, 12, "Teh plan.\n\n ", "The")])
        let after = Diagnostic(utf16Start: 12, utf16End: 15, original: "Its", kind: "Grammar", message: "",
                               edits: [edit(12, 15, "Its", "It's")])
        let wrong = Diagnostic(utf16Start: 16, utf16End: 17, original: "x", kind: "Grammar", message: "", edits: [])
        let result = CheckResult(revision: 3, diagnostics: [before, after, wrong], rejectedSpans: 0, rejectedEdits: 0)
        let eligible = TextRepresentationAdapter.filter(result, analysedText: text, unresolvedFrom: 9)
        XCTAssertEqual(eligible.diagnostics.count, 1)
        XCTAssertEqual(eligible.diagnostics.first?.edits, [edit(0, 3, "Teh", "The")])
        XCTAssertEqual(eligible.rejectedDiagnosticsByPolicy, 1)
        XCTAssertEqual(eligible.rejectedEditsByPolicy, 2)
        XCTAssertEqual(eligible.rejectedByValidation, 1)
        XCTAssertEqual(TextRepresentationAdapter.filter(result, analysedText: text, unresolvedFrom: nil).diagnostics.count, 2)
    }

    func testOverlappingDiagnosticsAreKeptAsOffered() {
        // Overlaps are allowed in a result; the host applies one edit and then voids the whole revision.
        let wide = Diagnostic(utf16Start: 0, utf16End: 8, original: "Teh plan", kind: "Style", message: "", edits: [edit(0, 8, "Teh plan", "The plan")])
        let narrow = Diagnostic(utf16Start: 0, utf16End: 3, original: "Teh", kind: "Spelling", message: "", edits: [edit(0, 3, "Teh", "The")])
        let result = CheckResult(revision: 1, diagnostics: [wide, narrow], rejectedSpans: 0, rejectedEdits: 0)
        XCTAssertEqual(TextRepresentationAdapter.filter(result, analysedText: text, unresolvedFrom: nil).diagnostics.count, 2)
    }

    func testRealCoreRangesSelectTheirOriginalInNSString() {
        let sample = "Teh plan \u{1F44D}\u{1F3FD} has a apple and the the end. Its a issue."
        let result = GrammarChecker().check(text: sample, revision: 1)
        XCTAssertFalse(result.diagnostics.isEmpty)
        for diagnostic in result.diagnostics {
            for edit in diagnostic.edits {
                let range = NSRange(location: Int(edit.utf16Start), length: Int(edit.utf16End - edit.utf16Start))
                XCTAssertEqual((sample as NSString).substring(with: range), edit.original)
            }
        }
        XCTAssertEqual(TextRepresentationAdapter.filter(result, analysedText: sample, unresolvedFrom: nil).rejectedByValidation, 0)
    }
}

final class KeychainCredentialSourceTests: XCTestCase {
    private let source = KeychainCredentialSource(service: "io.github.anyproof.AnyProof.test-\(UUID().uuidString)")
    private let canaryKey = "sk-test-zvkkeycanary-0002"

    override func tearDown() {
        source.remove(providerId: "test-provider")
    }

    func testStoredKeyIsReturnedPerCall() throws {
        try source.store(canaryKey, providerId: "test-provider")
        XCTAssertEqual(try source.credential(providerId: "test-provider"), canaryKey)
        XCTAssertEqual(try source.credential(providerId: "test-provider"), canaryKey)
    }

    func testMissingKeyIsReportedWithoutText() {
        XCTAssertThrowsError(try source.credential(providerId: "absent-provider")) { error in
            XCTAssertEqual(error as? CredentialError, .Missing)
        }
    }

    func testRemovedKeyIsGone() throws {
        try source.store(canaryKey, providerId: "test-provider")
        source.remove(providerId: "test-provider")
        XCTAssertThrowsError(try source.credential(providerId: "test-provider"))
    }
}

final class SelectionDriftWindowTests: XCTestCase {
    func testWindowCoversThreeCharactersEachSideInBothSpaces() throws {
        let window = try XCTUnwrap(ReplaceExecutor.contextWindow(around: CFRange(location: 10, length: 4), shift: -1, valueLength: 30))
        XCTAssertEqual(window.value, NSRange(location: 7, length: 10))
        XCTAssertEqual(window.selection.location, 6)
        XCTAssertEqual(window.selection.length, 10)
    }

    func testWindowIsClippedAtTheEdgesOfTheField() throws {
        let window = try XCTUnwrap(ReplaceExecutor.contextWindow(around: CFRange(location: 1, length: 3), shift: 1, valueLength: 5))
        XCTAssertEqual(window.value, NSRange(location: 0, length: 5))
        XCTAssertEqual(window.selection.location, 1)
    }

    func testShiftBeforeTheStartOfTheFieldHasNoWindow() {
        XCTAssertNil(ReplaceExecutor.contextWindow(around: CFRange(location: 0, length: 3), shift: -1, valueLength: 10))
    }
}
