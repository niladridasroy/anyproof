import Foundation
import WaCore

/// Keeps the spelling checker away from names: a capitalised word it does not know (Sanjay, Rahul) is far more
/// often a name than a typo, and its nearest dictionary word ("Raoul" for Rahul) is never what the writer meant.
public enum NameSpellingFilter {
    public static func withoutNameSpellings(_ diagnostics: [Diagnostic]) -> [Diagnostic] {
        diagnostics.filter { !($0.kind == "Spelling" && ($0.original.first?.isUppercase ?? false)) }
    }
}
