import Foundation
import WaCore

/// The user's own words (v1, product names): never flagged by the spelling checker and never changed by an AI
/// rewrite. Stored as a plain text file, one word per line, and edited in the setup window; matching ignores case.
public final class PersonalDictionary {
    public let fileURL: URL
    /// The words as the user wrote them, in the order added, without case-insensitive duplicates.
    public private(set) var entries: [String] = []
    public private(set) var words: Set<String> = []
    private var lastReadDate: Date?

    public init(fileURL: URL) {
        self.fileURL = fileURL
        reloadIfChanged()
    }

    /// Returns whether the word list changed.
    @discardableResult
    public func reloadIfChanged() -> Bool {
        let modified = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
        guard modified != lastReadDate else { return false }
        lastReadDate = modified
        let text = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
        let loaded = Self.unique(text.split(whereSeparator: \.isNewline).map(String.init))
        guard loaded != entries else { return false }
        set(loaded)
        return true
    }

    public func contains(_ word: String) -> Bool {
        words.contains(Self.key(word))
    }

    public func add(_ word: String) throws {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !contains(trimmed) else { return }
        try write(entries + [trimmed])
    }

    public func remove(_ word: String) throws {
        let key = Self.key(word)
        guard words.contains(key) else { return }
        try write(entries.filter { Self.key($0) != key })
    }

    private func write(_ updated: [String]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try updated.map { $0 + "\n" }.joined().write(to: fileURL, atomically: true, encoding: .utf8)
        set(updated)
        lastReadDate = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
    }

    private func set(_ updated: [String]) {
        entries = updated
        words = Set(updated.map(Self.key))
    }

    private static func unique(_ lines: [String]) -> [String] {
        var seen = Set<String>()
        return lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert(key($0)).inserted }
    }

    /// Drops grammar-checker flags on a dictionary word.
    public func withoutDictionaryWords(_ diagnostics: [Diagnostic]) -> [Diagnostic] {
        diagnostics.filter { !contains($0.original) }
    }

    /// Drops AI rewrites that change or remove a dictionary word the writer used.
    public func keepingDictionaryWords(_ diagnostics: [Diagnostic]) -> [Diagnostic] {
        guard !words.isEmpty else { return diagnostics }
        return diagnostics.filter { diagnostic in
            let kept = Set(Self.tokens(diagnostic.edits.first?.replacement ?? diagnostic.original))
            return Self.tokens(diagnostic.original).allSatisfy { !words.contains($0) || kept.contains($0) }
        }
    }

    private static func key(_ word: String) -> String {
        word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Word-like runs, so "v1," and "(v1)" still match "v1".
    private static func tokens(_ text: String) -> [String] {
        text.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." || $0 == "'") }
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".'-_")) }
    }
}
