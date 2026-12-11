import Foundation
import WaCore

/// Keeps the capital letter at the start of a sentence: some fixes (for example "Me and him" -> "he and I") come back lowercase.
public enum SentenceStartCasing {
    public static func apply(_ edit: TextEdit, in text: String) -> TextEdit {
        guard let originalFirst = edit.original.first, originalFirst.isUppercase,
              let replacementFirst = edit.replacement.first, replacementFirst.isLowercase,
              startsSentence(at: Int(edit.utf16Start), in: text) else { return edit }
        var cased = edit
        cased.replacement = replacementFirst.uppercased() + edit.replacement.dropFirst()
        return cased
    }

    static func startsSentence(at utf16Offset: Int, in text: String) -> Bool {
        let before = (text as NSString).substring(to: min(utf16Offset, (text as NSString).length))
        let trimmed = before.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        guard let last = trimmed.last else { return true }
        return last.isNewline || ".!?".contains(last)
    }
}
