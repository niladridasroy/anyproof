import Foundation
import WaCore

/// Keeps suggestions off tokens pasted into English text (API keys, hashes, IDs): any suggestion whose original text
/// holds such a word is dropped, so neither the word nor a sentence around it is underlined.
public enum TokenLikeWordFilter {
    private static let minimumTokenLength = 16
    private static let alwaysTokenLength = 24

    public static func withoutTokens(_ diagnostics: [Diagnostic]) -> [Diagnostic] {
        diagnostics.filter { !containsTokenLikeWord($0.original) }
    }

    static func containsTokenLikeWord(_ text: String) -> Bool {
        text.split(whereSeparator: \.isWhitespace).contains { word in
            word.count >= alwaysTokenLength || (word.count >= minimumTokenLength && word.contains(where: \.isNumber))
        }
    }
}
