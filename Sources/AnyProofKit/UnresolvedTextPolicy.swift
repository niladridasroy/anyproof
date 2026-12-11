import Foundation

/// Finds where an app's AXValue stops being a faithful copy of what the user sees. Apps such as Slack expose a
/// field both as one AXValue and as inline children: text runs (AXStaticText) and non-text elements (AXImage for
/// an emoji). Slack puts a two-line-feed placeholder in the value where the image sits, indistinguishable from a
/// real blank line by text alone, and its selection offsets drift after it. Everything from the first non-text
/// child, or from any value text no text child accounts for, is unresolved.
public enum UnresolvedTextPolicy {
    /// One inline child in document order: a text run, or a non-text element such as an image.
    public enum InlineChild: Equatable {
        case text(String)
        case nonText
    }

    /// UTF-16 offset of the first unresolved position, or nil when the children account for the whole value.
    /// Gaps of line breaks between text runs are resolved (paragraph breaks) unless a non-text child came first.
    /// Fields with no inline text children (native fields) have no child model, so the policy does not apply.
    public static func firstUnresolvedOffset(value: String, children: [InlineChild]) -> Int? {
        guard children.contains(where: { if case .text(let text) = $0 { return !text.isEmpty } else { return false } }) else {
            return nil
        }
        let full = value as NSString
        var cursor = 0
        for child in children {
            guard case .text(let text) = child else { return cursor }
            guard !text.isEmpty else { continue }
            let found = full.range(of: text, options: [], range: NSRange(location: cursor, length: full.length - cursor))
            guard found.location != NSNotFound else { return cursor }
            if !isOnlyLineBreaks(full.substring(with: NSRange(location: cursor, length: found.location - cursor))) {
                return cursor
            }
            cursor = found.location + found.length
        }
        guard cursor < full.length else { return nil }
        return isOnlyLineBreaks(full.substring(from: cursor)) ? nil : cursor
    }

    /// Whether a UTF-16 range may be shown or written: it must end at or before the first unresolved offset.
    public static func allows(rangeEnd: Int, unresolvedFrom: Int?) -> Bool {
        guard let unresolvedFrom else { return true }
        return rangeEnd <= unresolvedFrom
    }

    private static func isOnlyLineBreaks(_ text: String) -> Bool {
        text.allSatisfy { $0 == "\n" || $0 == "\r" || $0 == "\r\n" || $0 == "\u{2028}" || $0 == "\u{2029}" }
    }
}
