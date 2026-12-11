import ApplicationServices
import XCTest
@testable import AnyProofKit

final class SnapshotDeniedAppTests: XCTestCase {
    func testTerminalAppsAndIDEsAreNeverRead() {
        let element = AXUIElementCreateApplication(getpid())
        for bundleID in ["com.apple.Terminal", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "com.jetbrains.pycharm", "com.jetbrains.goland"] {
            XCTAssertEqual(SnapshotReader().refusal(for: element, bundleID: bundleID), .deniedApp)
        }
    }

    func testTerminalLabels() {
        XCTAssertTrue(SnapshotReader.isTerminalLabel("Terminal 1, zsh"))
        XCTAssertTrue(SnapshotReader.isTerminalLabel("  terminal"))
        XCTAssertFalse(SnapshotReader.isTerminalLabel("Message #terminal-team"))
        XCTAssertFalse(SnapshotReader.isTerminalLabel("text entry area"))
        XCTAssertFalse(SnapshotReader.isTerminalLabel(nil))
    }
}
