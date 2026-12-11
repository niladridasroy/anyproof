import XCTest

@testable import AnyProofKit

final class ToneCatalogPromptTests: XCTestCase {
    private func makeURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("tones.json")
    }

    private func writeRaw(_ json: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(json.utf8).write(to: url)
    }

    func testOldCustomToneUsesItsInstructionAsPrompt() throws {
        let url = makeURL()
        try writeRaw(#"{"tones":[{"name":"Pirate","instruction":"Write like a pirate"}]}"#, to: url)
        let catalog = ToneCatalog(fileURL: url)
        XCTAssertFalse(catalog.lastLoadFailed)
        XCTAssertEqual(catalog.customTones, [Tone(name: "Pirate", prompt: "Write like a pirate")])
    }

    func testBuiltInEntriesInAnOldFileAreDroppedAndCannotBeChanged() throws {
        let url = makeURL()
        let json = #"{"tones":[{"name":"More formal","prompt":"My own"},{"name":"Pirate","instruction":"Write like a pirate"}]}"#
        try writeRaw(json, to: url)
        let catalog = ToneCatalog(fileURL: url)
        XCTAssertEqual(catalog.tones.first { $0.name == "More formal" }?.prompt, ToneDefaultPrompts.moreFormal)
        XCTAssertEqual(catalog.customTones.map(\.name), ["Pirate"])
        XCTAssertEqual(ToneCatalog(fileURL: url).customTones.map(\.name), ["Pirate"])
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("More formal"))
    }

    func testOwnPromptWinsOverInstruction() throws {
        let url = makeURL()
        try writeRaw(#"{"tones":[{"name":"Pirate","instruction":"Write like a pirate","prompt":"Arr"}]}"#, to: url)
        XCTAssertEqual(ToneCatalog(fileURL: url).customTones.first?.prompt, "Arr")
    }

    func testOldToneWithNeitherPromptNorInstructionFailsToLoad() throws {
        let url = makeURL()
        try writeRaw(#"{"tones":[{"name":"Pirate"}]}"#, to: url)
        let catalog = ToneCatalog(fileURL: url)
        XCTAssertTrue(catalog.lastLoadFailed)
        XCTAssertEqual(catalog.tones, ToneCatalog.defaults)
    }

    func testDefaultsCarryTheFourPrompts() {
        XCTAssertEqual(ToneCatalog.defaults.map(\.prompt), [
            ToneDefaultPrompts.simplerAndClearer, ToneDefaultPrompts.moreFormal,
            ToneDefaultPrompts.moreNeutral, ToneDefaultPrompts.paraphrase,
        ])
    }

    func testToneInstructionsAppendThePromptForAnyModel() {
        XCTAssertEqual(Tone.instructions("Fix.", tonePrompt: nil), "Fix.")
        XCTAssertEqual(Tone.instructions("Fix.", tonePrompt: "Be formal."), "Fix. Rewrite goal: Be formal.")
    }

    func testEncodingWritesNameAndPromptOnly() throws {
        let data = try JSONEncoder().encode(Tone(name: "Pirate", prompt: "Write like a pirate"))
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys.sorted()
        XCTAssertEqual(keys, ["name", "prompt"])
    }
}
