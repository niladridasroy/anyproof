import Foundation

/// Follows one accepted sentence by position for 10 s after its replacement was verified, to tell
/// "accepted unchanged" from "accepted, then edited". The text lives in memory only, for this window.
public struct AcceptedSentenceWatch {
    public enum Verdict: Equatable { case unchanged, edited, unobserved }

    public static let windowNanoseconds: UInt64 = 10_000_000_000

    public private(set) var start: Int
    public private(set) var length: Int
    private var text: [UInt16]
    private let deadline: UInt64

    public init(text: String, start: Int, length: Int, verifiedAt: UInt64) {
        self.text = Array(text.utf16)
        self.start = start
        self.length = length
        deadline = verifiedAt &+ Self.windowNanoseconds
    }

    /// A new field value. Returns a verdict when the watch ends; assistant writes move the sentence but never end it.
    public mutating func observe(_ newText: String, byAssistant: Bool = false) -> Verdict? {
        let new = Array(newText.utf16)
        // A cleared field is a sent message or a removed field, not an edit of the sentence.
        if new.isEmpty { return .unobserved }
        guard new != text else { return nil }
        let limit = min(text.count, new.count)
        let prefix = zip(text, new).prefix { $0 == $1 }.count
        let suffix = min(zip(text.reversed(), new.reversed()).prefix { $0 == $1 }.count, limit - prefix)
        let changedStart = prefix, changedEnd = text.count - suffix
        let delta = new.count - text.count
        let end = start + length
        let overlaps = changedStart < changedEnd ? changedStart < end && changedEnd > start : changedStart > start && changedStart < end
        text = new
        if overlaps {
            if !byAssistant { return .edited }
            length = max(0, length + delta)
        } else if changedEnd <= start {
            start += delta
        }
        return nil
    }

    public func expire(now: UInt64) -> Verdict? { now >= deadline ? .unchanged : nil }
}
