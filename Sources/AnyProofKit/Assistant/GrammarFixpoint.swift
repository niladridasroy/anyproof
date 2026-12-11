import Foundation
import WaCore

/// Grammar fixes come in layers: fixing "Me and him goes" can reveal "Me and he". Re-checking the corrected
/// sentence until nothing changes lets one Accept go straight to the final sentence.
public enum GrammarFixpoint {
    public static let maxRounds = 3

    /// Applies `check`'s fixes to `sentence` until it finds none, nothing changes, or `maxRounds` is reached.
    /// Spelling fixes are never applied here: an unknown name would be "corrected" without the user ever seeing it.
    public static func settle(_ sentence: String, check: (String) -> [Diagnostic]) -> String {
        var current = sentence
        for _ in 0..<maxRounds {
            let fixes = check(current).filter { !$0.edits.isEmpty && $0.kind != "Spelling" }
            let next = applied(fixes, to: current)
            guard next != current else { break }
            current = next
        }
        return current
    }

    /// Each diagnostic's first edit, in text order, skipping any that overlaps an earlier one.
    public static func applied(_ diagnostics: [Diagnostic], to text: String) -> String {
        let source = text as NSString
        var result = ""
        var cursor = 0
        for edit in diagnostics.compactMap(\.edits.first).sorted(by: { $0.utf16Start < $1.utf16Start })
        where Int(edit.utf16Start) >= cursor && Int(edit.utf16End) <= source.length {
            result += source.substring(with: NSRange(location: cursor, length: Int(edit.utf16Start) - cursor)) + edit.replacement
            cursor = Int(edit.utf16End)
        }
        return result + source.substring(from: cursor)
    }
}
