import WaCore
import XCTest

@testable import AnyProofKit

final class PersonalDictionaryTests: XCTestCase {
    private func makeURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("dictionary.txt")
    }

    private func diagnostic(_ original: String, _ replacement: String, kind: String = "Spelling") -> Diagnostic {
        let length = UInt32(original.utf16.count)
        return Diagnostic(utf16Start: 0, utf16End: length, original: original, kind: kind, message: "m",
                          edits: [TextEdit(utf16Start: 0, utf16End: length, original: original, replacement: replacement)], ruleId: nil)
    }

    func testAddedWordPersistsAndIgnoresCase() throws {
        let url = makeURL()
        try PersonalDictionary(fileURL: url).add("v1")
        let reloaded = PersonalDictionary(fileURL: url)
        XCTAssertTrue(reloaded.contains("V1"))
        XCTAssertFalse(reloaded.contains("v2"))
    }

    func testAddingTwiceWritesOnce() throws {
        let url = makeURL()
        let dictionary = PersonalDictionary(fileURL: url)
        try dictionary.add("v1")
        try dictionary.add("V1")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "v1\n")
    }

    func testHandEditedFileIsReloaded() throws {
        let url = makeURL()
        let dictionary = PersonalDictionary(fileURL: url)
        try dictionary.add("v1")
        try "v1\nKubernetes\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        dictionary.reloadIfChanged()
        XCTAssertTrue(dictionary.contains("kubernetes"))
    }

    func testEntriesKeepCasingAndRemoveRewritesTheFile() throws {
        let url = makeURL()
        let dictionary = PersonalDictionary(fileURL: url)
        try dictionary.add("Kubernetes")
        try dictionary.add("v1")
        try dictionary.add("KUBERNETES")
        XCTAssertEqual(dictionary.entries, ["Kubernetes", "v1"])
        try dictionary.remove("kubernetes")
        XCTAssertEqual(dictionary.entries, ["v1"])
        XCTAssertFalse(dictionary.contains("Kubernetes"))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "v1\n")
        XCTAssertEqual(PersonalDictionary(fileURL: url).entries, ["v1"])
    }

    func testGrammarFlagOnDictionaryWordIsDropped() throws {
        let dictionary = PersonalDictionary(fileURL: makeURL())
        try dictionary.add("v1")
        let kept = dictionary.withoutDictionaryWords([diagnostic("v1", "vi"), diagnostic("teh", "the")])
        XCTAssertEqual(kept.map(\.original), ["teh"])
    }

    func testAIRewriteThatChangesDictionaryWordIsDropped() throws {
        let dictionary = PersonalDictionary(fileURL: makeURL())
        try dictionary.add("v1")
        let rewrites = [diagnostic("We shipped v1 today.", "We shipped vi today.", kind: "Rewrite"),
                        diagnostic("we shipped v1, finally", "We shipped v1, finally.", kind: "Rewrite"),
                        diagnostic("no dictionary words here", "No dictionary words here.", kind: "Rewrite")]
        XCTAssertEqual(dictionary.keepingDictionaryWords(rewrites).map(\.original), ["we shipped v1, finally", "no dictionary words here"])
    }
}
