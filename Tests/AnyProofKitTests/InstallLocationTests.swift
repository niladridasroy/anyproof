import XCTest
@testable import AnyProofKit

final class InstallLocationTests: XCTestCase {
    func testTheDiskImageAndTranslocatedCopiesAreTemporary() {
        XCTAssertTrue(InstallLocation.isTemporary(bundlePath: "/Volumes/AnyProof/AnyProof.app"))
        XCTAssertTrue(InstallLocation.isTemporary(
            bundlePath: "/private/var/folders/x1/abc/T/AppTranslocation/0F3C-41A2/d/AnyProof.app"))
    }

    func testInstalledCopiesAreNotTemporary() {
        XCTAssertFalse(InstallLocation.isTemporary(bundlePath: "/Applications/AnyProof.app"))
        XCTAssertFalse(InstallLocation.isTemporary(bundlePath: "/Users/someone/Applications/AnyProof.app"))
        XCTAssertFalse(InstallLocation.isTemporary(bundlePath: "/Users/someone/projects/anyproof/build/AnyProof.app"))
    }
}
