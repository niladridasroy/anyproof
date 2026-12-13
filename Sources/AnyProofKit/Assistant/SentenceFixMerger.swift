import Foundation
import WaCore

/// Folds several grammar fixes in one sentence into a single whole-sentence fix, so one Accept finishes the sentence.
/// A spacing fix alone is widened the same way: an underline under two spaces is too small to see or hover.
public enum SentenceFixMerger {
    private static let terminators: Set<UInt16> = [46, 33, 63]
    private static let lineBreaks: Set<UInt16> = [10, 13]
    private static let spellingKinds: Set<String> = ["Spelling", "Typo"]

    /// A misspelling, or a sentence fix made only of misspellings: certain enough to show before the AI answers.
    public static func isSpelling(_ diagnostic: Diagnostic) -> Bool { spellingKinds.contains(diagnostic.kind) }

    public static func merge(_ diagnostics: [Diagnostic], in text: String) -> [Diagnostic] {
        let units = Array(text.utf16)
        var order: [Range<Int>] = []
        var groups: [Range<Int>: [Diagnostic]] = [:]
        for diagnostic in diagnostics {
            let sentence = sentenceRange(containing: Int(diagnostic.utf16Start), in: units)
            if groups[sentence] == nil { order.append(sentence) }
            groups[sentence, default: []].append(diagnostic)
        }
        return order.flatMap { sentence in mergeGroup(groups[sentence] ?? [], sentence: sentence, text: text as NSString) }
    }

    private static func mergeGroup(_ group: [Diagnostic], sentence: Range<Int>, text: NSString) -> [Diagnostic] {
        guard group.count > 1 || group.contains(where: isSpacingFix) else { return group }
        var corrected = ""
        var cursor = sentence.lowerBound
        var unmerged: [Diagnostic] = []
        var merged = 0
        var allSpelling = true
        for diagnostic in group.sorted(by: { $0.utf16Start < $1.utf16Start }) {
            guard let edit = diagnostic.edits.first, Int(edit.utf16Start) >= cursor, Int(edit.utf16End) <= sentence.upperBound else {
                unmerged.append(diagnostic)
                continue
            }
            corrected += text.substring(with: NSRange(location: cursor, length: Int(edit.utf16Start) - cursor)) + edit.replacement
            cursor = Int(edit.utf16End)
            merged += 1
            allSpelling = allSpelling && isSpelling(diagnostic)
        }
        guard merged > 1 || group.contains(where: isSpacingFix) else { return group }
        corrected += text.substring(with: NSRange(location: cursor, length: sentence.upperBound - cursor))
        let original = text.substring(with: NSRange(location: sentence.lowerBound, length: sentence.count))
        let start = UInt32(sentence.lowerBound), end = UInt32(sentence.upperBound)
        let whole = Diagnostic(utf16Start: start, utf16End: end, original: original, kind: allSpelling ? "Spelling" : "Grammar", message: merged == 1 ? group[0].message : "\(merged) fixes",
                               edits: [TextEdit(utf16Start: start, utf16End: end, original: original, replacement: corrected)],
                               ruleId: "harper.merged")
        return [whole] + unmerged
    }

    private static func isSpacingFix(_ diagnostic: Diagnostic) -> Bool {
        !diagnostic.original.isEmpty && diagnostic.original.allSatisfy { $0 == " " || $0 == "\t" }
    }

    /// The sentence around `offset`: from after the previous ". ", "! ", "? " or line break, to its own end mark.
    public static func sentenceRange(containing offset: Int, in units: [UInt16]) -> Range<Int> {
        func isSpace(_ unit: UInt16) -> Bool { unit == 32 || unit == 9 || lineBreaks.contains(unit) }
        var start = min(offset, units.count)
        while start > 0 {
            let previous = units[start - 1]
            if lineBreaks.contains(previous) { break }
            if start >= 2, terminators.contains(units[start - 2]), isSpace(previous) { break }
            start -= 1
        }
        while start < offset, isSpace(units[start]) { start += 1 }
        var end = min(offset, units.count)
        while end < units.count {
            let unit = units[end]
            if lineBreaks.contains(unit) { break }
            end += 1
            if terminators.contains(unit), end == units.count || isSpace(units[end]) { break }
        }
        return start..<end
    }
}
