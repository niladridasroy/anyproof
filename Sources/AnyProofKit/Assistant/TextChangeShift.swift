import Foundation
import WaCore

/// Carries suggestions across an edit: those the edit did not touch move to their new offsets, the rest are dropped.
public enum TextChangeShift {
    /// The changed span in `new` (UTF-16), from the common prefix and suffix of the two texts.
    public static func changedRange(from old: String, to new: String) -> Range<Int> {
        let (prefix, suffix) = commonEnds(Array(old.utf16), Array(new.utf16))
        return prefix..<(new.utf16.count - suffix)
    }

    public static func shift(_ diagnostics: [Diagnostic], from old: String, to new: String) -> [Diagnostic] {
        let oldUnits = Array(old.utf16)
        let (prefix, suffix) = commonEnds(oldUnits, Array(new.utf16))
        let oldChangedEnd = oldUnits.count - suffix
        let delta = new.utf16.count - oldUnits.count
        let text = new as NSString
        return diagnostics.compactMap { diagnostic in
            let start = Int(diagnostic.utf16Start), end = Int(diagnostic.utf16End)
            // Touching the change counts as touched: typing onto the end of a flagged word changes that word.
            let offset: Int
            if end < prefix { offset = 0 } else if start > oldChangedEnd { offset = delta } else { return nil }
            var moved = diagnostic
            moved.utf16Start = UInt32(start + offset)
            moved.utf16End = UInt32(end + offset)
            moved.edits = diagnostic.edits.map { edit in
                var shifted = edit
                shifted.utf16Start = UInt32(Int(edit.utf16Start) + offset)
                shifted.utf16End = UInt32(Int(edit.utf16End) + offset)
                return shifted
            }
            let range = NSRange(location: start + offset, length: end - start)
            guard NSMaxRange(range) <= text.length, text.substring(with: range) == diagnostic.original else { return nil }
            return moved
        }
    }

    private static func commonEnds(_ old: [UInt16], _ new: [UInt16]) -> (prefix: Int, suffix: Int) {
        let prefix = zip(old, new).prefix { $0 == $1 }.count
        let suffix = min(zip(old.reversed(), new.reversed()).prefix { $0 == $1 }.count, min(old.count, new.count) - prefix)
        return (prefix, suffix)
    }
}
