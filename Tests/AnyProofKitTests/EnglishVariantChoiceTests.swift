import WaCore
import XCTest

@testable import AnyProofKit

final class EnglishVariantChoiceTests: XCTestCase {
    func testMacLanguageDecides() {
        XCTAssertEqual(EnglishVariantChoice.fromMac(preferredLanguages: ["en-IN", "ja-IN"], region: "IN"), .indian)
        XCTAssertEqual(EnglishVariantChoice.fromMac(preferredLanguages: ["en-GB"], region: "US"), .british)
        XCTAssertEqual(EnglishVariantChoice.fromMac(preferredLanguages: ["en-AU"], region: nil), .australian)
        XCTAssertEqual(EnglishVariantChoice.fromMac(preferredLanguages: ["en-CA"], region: nil), .canadian)
        XCTAssertEqual(EnglishVariantChoice.fromMac(preferredLanguages: ["en-NZ"], region: nil), .british)
        XCTAssertEqual(EnglishVariantChoice.fromMac(preferredLanguages: ["en-US"], region: "GB"), .american)
    }

    func testRegionDecidesWhenTheLanguageHasNone() {
        XCTAssertEqual(EnglishVariantChoice.fromMac(preferredLanguages: ["fr-FR", "en"], region: "GB"), .british)
        XCTAssertEqual(EnglishVariantChoice.fromMac(preferredLanguages: ["de-DE"], region: "DE"), .american)
    }

    func testNamesRoundTrip() {
        for variant in EnglishVariantChoice.all {
            XCTAssertEqual(EnglishVariantChoice.variant(named: EnglishVariantChoice.name(variant)), variant)
        }
    }
}
