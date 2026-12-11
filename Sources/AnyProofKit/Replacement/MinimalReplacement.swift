import Foundation

/// The smallest span of an edit that actually changes. Rich editors (Chromium, ProseMirror) drop the line break when a
/// paste replaces a whole line's text, so the shared start and end of the old and new text stay untouched.
public enum MinimalReplacement {
    public static func narrowed(range: CFRange, original: String, replacement: String)
        -> (range: CFRange, original: String, replacement: String) {
        let old = Array(original), new = Array(replacement)
        var prefix = 0
        while prefix < old.count, prefix < new.count, old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < old.count - prefix, suffix < new.count - prefix,
              old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        let oldMiddle = String(old[prefix..<(old.count - suffix)])
        let newMiddle = String(new[prefix..<(new.count - suffix)])
        let start = range.location + String(old[..<prefix]).utf16.count
        return (CFRange(location: start, length: oldMiddle.utf16.count), oldMiddle, newMiddle)
    }
}
