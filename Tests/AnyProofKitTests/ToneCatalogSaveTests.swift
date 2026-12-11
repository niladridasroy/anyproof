import XCTest

@testable import AnyProofKit

final class ToneCatalogSaveTests: XCTestCase {
    private func makeURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("tones.json")
    }

    func testSaveWritesAndReloads() throws {
        let url = makeURL()
        let catalog = ToneCatalog(fileURL: url)
        try catalog.save([Tone(name: "Short", prompt: "Make this shorter")])
        XCTAssertEqual(catalog.tones.map(\.name), ToneCatalog.defaults.map(\.name) + ["Short"])
        XCTAssertFalse(catalog.reloadIfChanged())
        XCTAssertFalse(catalog.lastLoadFailed)
        XCTAssertEqual(ToneCatalog(fileURL: url).customTones, [Tone(name: "Short", prompt: "Make this shorter")])
    }

    func testSaveRejectsEmptyOrOversizedPromptAndKeepsFile() throws {
        let url = makeURL()
        let catalog = ToneCatalog(fileURL: url)
        let bytesBefore = try Data(contentsOf: url)
        for prompt in ["", "  \n ", String(repeating: "a", count: ToneCatalog.maxPromptLength + 1)] {
            XCTAssertThrowsError(try catalog.save([Tone(name: "Bad", prompt: prompt)])) { error in
                XCTAssertEqual(error as? ToneSaveError, .badPrompt(name: "Bad"))
            }
        }
        XCTAssertEqual(try Data(contentsOf: url), bytesBefore)
        XCTAssertEqual(catalog.tones, ToneCatalog.defaults)
    }

    func testSaveRejectsEmptyName() {
        let catalog = ToneCatalog(fileURL: makeURL())
        XCTAssertThrowsError(try catalog.save([Tone(name: "  ", prompt: "Paraphrase this")])) { error in
            XCTAssertEqual(error as? ToneSaveError, .unnamed)
        }
    }

    func testSaveRejectsDuplicateNames() {
        let catalog = ToneCatalog(fileURL: makeURL())
        let tones = [Tone(name: "Short", prompt: "Make this shorter"), Tone(name: "Short", prompt: "Cut this down")]
        XCTAssertThrowsError(try catalog.save(tones)) { error in
            XCTAssertEqual(error as? ToneSaveError, .duplicateName("Short"))
        }
    }

    func testSavingNoCustomTonesKeepsTheBuiltIns() throws {
        let catalog = ToneCatalog(fileURL: makeURL())
        try catalog.save([Tone(name: "Short", prompt: "Make this shorter")])
        try catalog.save([])
        XCTAssertEqual(catalog.tones, ToneCatalog.defaults)
    }

    func testCustomToneCannotTakeABuiltInName() {
        let catalog = ToneCatalog(fileURL: makeURL())
        XCTAssertThrowsError(try catalog.save([Tone(name: "More formal", prompt: "Mine")])) { error in
            XCTAssertEqual(error as? ToneSaveError, .duplicateName("More formal"))
        }
        XCTAssertEqual(catalog.tones, ToneCatalog.defaults)
    }
}
