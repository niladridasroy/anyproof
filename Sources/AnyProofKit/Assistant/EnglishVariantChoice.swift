import Foundation
import WaCore

/// Names for the English variants and the default taken from the Mac's language settings.
public enum EnglishVariantChoice {
    public static let all: [EnglishVariant] = [.indian, .british, .american, .canadian, .australian]

    /// Regions that write British spelling without a dialect of their own in the grammar checker.
    private static let britishSpellingRegions: Set<String> = ["GB", "IE", "NZ", "ZA", "SG", "HK", "MY", "PK", "NG", "KE", "MT"]

    public static func name(_ variant: EnglishVariant) -> String {
        switch variant {
        case .american: return "American"
        case .british: return "British"
        case .canadian: return "Canadian"
        case .australian: return "Australian"
        case .indian: return "Indian"
        }
    }

    public static func variant(named name: String) -> EnglishVariant? {
        all.first { self.name($0) == name }
    }

    /// The first English entry in the Mac's preferred languages decides, then the Mac's region; American otherwise.
    public static func fromMac(preferredLanguages: [String] = Locale.preferredLanguages,
                               region: String? = Locale.current.region?.identifier) -> EnglishVariant {
        let english = preferredLanguages.first { $0.lowercased().hasPrefix("en") }
        let languageRegion = english.flatMap { Locale(identifier: $0).region?.identifier }
        switch (languageRegion ?? region)?.uppercased() {
        case "IN": return .indian
        case "AU": return .australian
        case "CA": return .canadian
        case let code? where britishSpellingRegions.contains(code): return .british
        default: return .american
        }
    }
}
