import Foundation
import XCTest
@testable import AnyProofKit
import WaCore

final class AcceptedSentenceWatchTests: XCTestCase {
    let field = "First one. The accepted sentence. Last one."
    var sentenceStart: Int { (field as NSString).range(of: "The accepted sentence.").location }
    func watch() -> AcceptedSentenceWatch {
        AcceptedSentenceWatch(text: field, start: sentenceStart, length: ("The accepted sentence." as NSString).length, verifiedAt: 0)
    }

    func testEditInsideTheSentenceCountsAsEdited() {
        var watch = watch()
        XCTAssertEqual(watch.observe(field.replacingOccurrences(of: "accepted", with: "acepted")), .edited)
    }

    func testEditBeforeTheSentenceShiftsItAndIsIgnored() {
        var watch = watch()
        XCTAssertNil(watch.observe("Very " + field))
        XCTAssertEqual(watch.start, sentenceStart + 5)
        XCTAssertEqual(watch.observe(("Very " + field).replacingOccurrences(of: "sentence", with: "line")), .edited)
    }

    func testTypingAfterTheSentenceIsIgnored() {
        var watch = watch()
        XCTAssertNil(watch.observe(field + " More"))
        XCTAssertNil(watch.observe(field.replacingOccurrences(of: "Last", with: "Final")))
    }

    func testAssistantWriteInsideTheSentenceDoesNotCount() {
        var watch = watch()
        let fixed = field.replacingOccurrences(of: "accepted", with: "approved")
        XCTAssertNil(watch.observe(fixed, byAssistant: true))
        XCTAssertEqual(watch.observe(fixed.replacingOccurrences(of: "approved", with: "aproved")), .edited)
    }

    func testClearedFieldIsUnobserved() {
        var watch = watch()
        XCTAssertEqual(watch.observe(""), .unobserved)
    }

    func testUnchangedOnlyAfterTheFullWindow() {
        let watch = watch()
        XCTAssertNil(watch.expire(now: AcceptedSentenceWatch.windowNanoseconds - 1))
        XCTAssertEqual(watch.expire(now: AcceptedSentenceWatch.windowNanoseconds), .unchanged)
    }
}

final class OutcomeCounterStoreTests: XCTestCase {
    func testCountsPersistAsIntegersOnly() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("outcomes-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = OutcomeCounterStore(fileURL: url)
        store.add(.acceptedUnchanged, bundleID: "com.example.app")
        store.add(.guardRejected, bundleID: "com.example.app", count: 3)
        store.add(.guardRejected, bundleID: "com.example.app", count: 0)
        let reloaded = OutcomeCounterStore(fileURL: url)
        XCTAssertEqual(reloaded.total(.acceptedUnchanged), 1)
        XCTAssertEqual(reloaded.total(.guardRejected), 3)
        let json = try XCTUnwrap(String(data: Data(contentsOf: url), encoding: .utf8))
        XCTAssertTrue(json.contains("\"guard_rejected\" : 3"))
    }
}

final class SentenceStartCasingTests: XCTestCase {
    func edit(_ text: String, _ original: String, _ replacement: String) -> (TextEdit, String) {
        let start = UInt32((text as NSString).range(of: original).location)
        return (TextEdit(utf16Start: start, utf16End: start + UInt32((original as NSString).length), original: original, replacement: replacement), text)
    }

    func testCapitalisesAFixAtTheStartOfTheText() {
        let (fix, text) = edit("Me and him goes home.", "Me and him", "he and I")
        XCTAssertEqual(SentenceStartCasing.apply(fix, in: text).replacement, "He and I")
    }

    func testCapitalisesAFixAfterAFullStopOrNewline() {
        let (afterStop, text) = edit("We left. Me and him stayed.", "Me and him", "he and I")
        XCTAssertEqual(SentenceStartCasing.apply(afterStop, in: text).replacement, "He and I")
        let (afterNewline, lines) = edit("First line\nMe and him stayed.", "Me and him", "he and I")
        XCTAssertEqual(SentenceStartCasing.apply(afterNewline, in: lines).replacement, "He and I")
    }

    func testLeavesFixesInsideASentenceAlone() {
        let (inside, text) = edit("Yesterday Me and him stayed.", "Me and him", "he and I")
        XCTAssertEqual(SentenceStartCasing.apply(inside, in: text).replacement, "he and I")
        let (lowercase, other) = edit("me and him stayed.", "me and him", "he and I")
        XCTAssertEqual(SentenceStartCasing.apply(lowercase, in: other).replacement, "he and I")
    }
}

final class SentenceFixMergerTests: XCTestCase {
    func fix(_ text: String, _ original: String, _ replacement: String, kind: String = "Grammar") -> Diagnostic {
        let start = UInt32((text as NSString).range(of: original).location)
        let end = start + UInt32((original as NSString).length)
        return Diagnostic(utf16Start: start, utf16End: end, original: original, kind: kind, message: "m",
                          edits: [TextEdit(utf16Start: start, utf16End: end, original: original, replacement: replacement)], ruleId: "harper.x")
    }

    func testSeveralFixesInOneSentenceBecomeOneWholeSentenceFix() {
        let text = "We left. Their going to call you tomorrow, but they doesn't know you're number yet. Bye."
        let merged = SentenceFixMerger.merge([fix(text, "Their", "They're"), fix(text, "doesn't", "don't"), fix(text, "you're", "your")], in: text)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].original, "Their going to call you tomorrow, but they doesn't know you're number yet.")
        XCTAssertEqual(merged[0].edits.first?.replacement, "They're going to call you tomorrow, but they don't know your number yet.")
    }

    func testASentenceOfOnlyMisspellingsStaysASpellingFix() {
        let text = "I recieved the pakage. Its here, they was late."
        let spelling = SentenceFixMerger.merge([fix(text, "recieved", "received", kind: "Spelling"),
                                                fix(text, "pakage", "package", kind: "Typo")], in: text)
        XCTAssertTrue(SentenceFixMerger.isSpelling(spelling[0]))
        let mixed = SentenceFixMerger.merge([fix(text, "Its", "It's", kind: "Spelling"), fix(text, "was", "were")], in: text)
        XCTAssertFalse(SentenceFixMerger.isSpelling(mixed[0]))
    }

    func testFixesInDifferentSentencesStaySeparate() {
        let text = "Their here. It need work."
        let merged = SentenceFixMerger.merge([fix(text, "Their", "They're"), fix(text, "need", "needs")], in: text)
        XCTAssertEqual(merged.map { $0.edits.first?.replacement }, ["They're", "needs"])
    }

    func testSentenceEndsAtALineBreak() {
        let text = "first line has no stop\nIts a nice day, lets go"
        let merged = SentenceFixMerger.merge([fix(text, "Its", "It's"), fix(text, "lets", "let's")], in: text)
        XCTAssertEqual(merged.first?.original, "Its a nice day, lets go")
        XCTAssertEqual(merged.first?.edits.first?.replacement, "It's a nice day, let's go")
    }
}

final class TextChangeShiftTests: XCTestCase {
    func flag(_ text: String, _ original: String) -> Diagnostic {
        let start = UInt32((text as NSString).range(of: original).location)
        let end = start + UInt32((original as NSString).length)
        return Diagnostic(utf16Start: start, utf16End: end, original: original, kind: "Grammar", message: "m",
                          edits: [TextEdit(utf16Start: start, utf16End: end, original: original, replacement: "x")], ruleId: "harper.x")
    }

    func testEditsElsewhereKeepAndMoveSuggestions() {
        let old = "Teh first. Their here. It need work."
        let new = "Teh first one. Their here. It need work."
        let kept = TextChangeShift.shift([flag(old, "Teh"), flag(old, "Their"), flag(old, "need")], from: old, to: new)
        XCTAssertEqual(kept.map(\.original), ["Teh", "Their", "need"])
        XCTAssertEqual(kept.map { Int($0.utf16Start) }, [0, 15, 30])
        XCTAssertEqual(kept[1].edits.first?.utf16Start, 15)
    }

    func testEditTouchingASuggestionDropsIt() {
        let old = "It need work. Their here."
        let new = "It needs work. Their here."
        let kept = TextChangeShift.shift([flag(old, "need"), flag(old, "Their")], from: old, to: new)
        XCTAssertEqual(kept.map(\.original), ["Their"])
        XCTAssertEqual(TextChangeShift.changedRange(from: old, to: new), 7..<8)
    }
}

final class SpacingFixTests: XCTestCase {
    func testALoneSpacingFixBecomesAWholeSentenceFix() {
        let text = "Fine here. The cat sat  on the mat."
        let start = UInt32((text as NSString).range(of: "  ").location)
        let spaces = Diagnostic(utf16Start: start, utf16End: start + 2, original: "  ", kind: "Formatting", message: "There are 2 spaces",
                                edits: [TextEdit(utf16Start: start, utf16End: start + 2, original: "  ", replacement: " ")], ruleId: "harper.Spaces")
        let merged = SentenceFixMerger.merge([spaces], in: text)
        XCTAssertEqual(merged.first?.original, "The cat sat  on the mat.")
        XCTAssertEqual(merged.first?.edits.first?.replacement, "The cat sat on the mat.")
        XCTAssertEqual(merged.first?.message, "There are 2 spaces")
    }
}

final class GrammarFixpointTests: XCTestCase {
    func fix(_ text: String, _ original: String, _ replacement: String, kind: String = "Agreement") -> Diagnostic {
        let start = UInt32((text as NSString).range(of: original).location)
        let end = start + UInt32((original as NSString).length)
        return Diagnostic(utf16Start: start, utf16End: end, original: original, kind: kind, message: "m",
                          edits: [TextEdit(utf16Start: start, utf16End: end, original: original, replacement: replacement)], ruleId: "harper.x")
    }

    func testLayeredFixesReachTheFinalSentence() {
        let settled = GrammarFixpoint.settle("Me and he went to the market.") { text in
            text.hasPrefix("Me and he") ? [self.fix(text, "Me and he", "He and I")] : []
        }
        XCTAssertEqual(settled, "He and I went to the market.")
    }

    func testSpellingFixesAreNeverAppliedSilently() {
        let settled = GrammarFixpoint.settle("Okonkwo went home.") { text in [self.fix(text, "Okonkwo", "Okonko", kind: "Spelling")] }
        XCTAssertEqual(settled, "Okonkwo went home.")
    }

    func testStopsAfterMaxRoundsWhenFixesKeepChanging() {
        var rounds = 0
        _ = GrammarFixpoint.settle("a") { text in
            rounds += 1
            return [self.fix(text, text, text + "a")]
        }
        XCTAssertEqual(rounds, GrammarFixpoint.maxRounds)
    }
}

final class ToneCatalogTests: XCTestCase {
    func makeURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("tones-\(UUID().uuidString).json")
    }

    func testCatalogWritesDefaultsWhenMissing() {
        let url = makeURL()
        let catalog = ToneCatalog(fileURL: url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(catalog.tones, ToneCatalog.defaults)
        XCTAssertEqual(catalog.tones.count, 4)
    }

    func testMalformedFileKeepsLastGoodTones() throws {
        let url = makeURL()
        let catalog = ToneCatalog(fileURL: url)
        try Data("{not json".utf8).write(to: url)
        XCTAssertFalse(catalog.reloadIfChanged())
        XCTAssertEqual(catalog.tones, ToneCatalog.defaults)
    }

    func testEditedFileIsReloaded() throws {
        let url = makeURL()
        let catalog = ToneCatalog(fileURL: url)
        let custom = Tone(name: "Pirate", prompt: "Write this like a pirate")
        try JSONEncoder().encode(["tones": [custom]]).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        XCTAssertTrue(catalog.reloadIfChanged())
        XCTAssertEqual(catalog.tones, ToneCatalog.defaults + [custom])
    }

    func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(Double.random(in: 60...6_000))],
                                              ofItemAtPath: url.path)
    }

    func testCurlyQuotesFromTextEditAreAccepted() throws {
        let url = makeURL()
        let catalog = ToneCatalog(fileURL: url)
        try write("{\u{201C}tones\u{201D}: [{\u{201C}name\u{201D}: \u{201C}Pirate\u{201D}, \u{201C}instruction\u{201D}: \u{201C}Write like a pirate\u{201D}}]}", to: url)
        XCTAssertTrue(catalog.reloadIfChanged())
        XCTAssertEqual(catalog.customTones, [Tone(name: "Pirate", prompt: "Write like a pirate")])
        XCTAssertFalse(catalog.lastLoadFailed)
    }

    func testBadPromptOrNameKeepsLastGoodTones() throws {
        let url = makeURL()
        let catalog = ToneCatalog(fileURL: url)
        let bad = [Tone(name: "Bad", prompt: " \n "), Tone(name: "Bad", prompt: String(repeating: "a", count: ToneCatalog.maxPromptLength + 1)),
                   Tone(name: "  ", prompt: "Paraphrase this")]
        for badTone in bad {
            let tones = [Tone(name: "Good", prompt: "Paraphrase this"), badTone]
            try write(String(decoding: JSONEncoder().encode(["tones": tones]), as: UTF8.self), to: url)
            XCTAssertFalse(catalog.reloadIfChanged())
            XCTAssertTrue(catalog.lastLoadFailed)
            XCTAssertEqual(catalog.tones, ToneCatalog.defaults)
        }
    }

    func testGoodLoadClearsTheFailure() throws {
        let url = makeURL()
        let catalog = ToneCatalog(fileURL: url)
        try write("{not json", to: url)
        XCTAssertFalse(catalog.reloadIfChanged())
        XCTAssertTrue(catalog.lastLoadFailed)
        let longest = Tone(name: "Long", prompt: String(repeating: "a", count: ToneCatalog.maxPromptLength))
        try write(String(decoding: JSONEncoder().encode(["tones": [longest]]), as: UTF8.self), to: url)
        XCTAssertTrue(catalog.reloadIfChanged())
        XCTAssertFalse(catalog.lastLoadFailed)
        XCTAssertEqual(catalog.customTones, [longest])
    }

    func testUnknownToneNameFallsBackToDefault() {
        let catalog = ToneCatalog(fileURL: makeURL())
        XCTAssertEqual(catalog.tone(named: "Gone")?.name, "Simpler and clearer")
        XCTAssertEqual(catalog.tone(named: nil)?.name, "Simpler and clearer")
        XCTAssertEqual(catalog.tone(named: "Paraphrase")?.prompt, ToneDefaultPrompts.paraphrase)
    }
}

final class ImprovementFilterTests: XCTestCase {
    func diagnostic(_ text: String, _ original: String, replacement: String) -> Diagnostic {
        let start = UInt32((text as NSString).range(of: original).location)
        let end = start + UInt32((original as NSString).length)
        return Diagnostic(utf16Start: start, utf16End: end, original: original, kind: "Improve", message: "m",
                          edits: [TextEdit(utf16Start: start, utf16End: end, original: original, replacement: replacement)], ruleId: nil)
    }

    func testBlueHiddenOnSentencesWithRed() {
        let text = "Their here. It is fine."
        let red = [diagnostic(text, "Their", replacement: "They're")]
        let blue = [diagnostic(text, "Their here.", replacement: "They are here."),
                    diagnostic(text, "It is fine.", replacement: "It is all good.")]
        let visible = ImprovementFilter.visible(blue, red: red, in: text)
        XCTAssertEqual(visible.map(\.original), ["It is fine."])
    }

    func testBlueRewriteIdenticalToOriginalIsDropped() {
        let text = "It is fine."
        let blue = [diagnostic(text, "It is fine.", replacement: "It is fine.")]
        XCTAssertTrue(ImprovementFilter.visible(blue, red: [], in: text).isEmpty)
    }
}

final class ImproveCountsTests: XCTestCase {
    func testImproveCountsUsePrefix() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("counts-\(UUID().uuidString).json")
        let store = OutcomeCounterStore(fileURL: url)
        store.add(.acceptedUnchanged, bundleID: "b", improve: true)
        let contents = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(contents.contains("\"improve_accepted_unchanged\" : 1"))
        XCTAssertFalse(contents.contains("\"accepted_unchanged\""))
    }
}

final class ShownCountTests: XCTestCase {
    func testBlueShownIsCountedUnderTheImprovePrefix() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("shown-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        OutcomeCounterStore(fileURL: url).add(.shown, bundleID: "com.example.app", improve: true)
        let json = try XCTUnwrap(String(data: Data(contentsOf: url), encoding: .utf8))
        XCTAssertTrue(json.contains("\"improve_shown\" : 1"))
    }
}
