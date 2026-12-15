import XCTest
@testable import AnyProofKit

final class DiagnosticFilesTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testNothingIsWrittenWhenTheSwitchIsOff() {
        let files = DiagnosticFiles(folder: folder, enabled: false)
        files.write("rev=1\n", to: .latencyTrace)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.url(.latencyTrace).path))
    }

    func testFilesAreWrittenWhenTheSwitchIsOn() throws {
        let files = DiagnosticFiles(folder: folder, enabled: true)
        files.write("rev=1\n", to: .lastDraw)
        XCTAssertEqual(try String(contentsOf: files.url(.lastDraw), encoding: .utf8), "rev=1\n")
    }

    func testRemoveAllClearsFilesAnEarlierVersionWrote() throws {
        let files = DiagnosticFiles(folder: folder, enabled: false)
        for file in DiagnosticFiles.File.allCases { try "x".write(to: files.url(file), atomically: true, encoding: .utf8) }
        files.removeAll()
        for file in DiagnosticFiles.File.allCases { XCTAssertFalse(FileManager.default.fileExists(atPath: files.url(file).path)) }
    }
}
