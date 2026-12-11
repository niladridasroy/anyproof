import Foundation

/// The six mutually exclusive outcomes of a shown suggestion, plus suggestions whose outcome could not be observed.
public enum SuggestionOutcome: String, CaseIterable, Codable {
    case acceptedUnchanged = "accepted_unchanged"
    case acceptedThenEdited = "accepted_then_edited"
    case dismissedWrong = "dismissed_wrong"
    case dismissedNoBetter = "dismissed_no_better"
    case guardRejected = "guard_rejected"
    case meaningError = "meaning_fact_term_error"
    case unobserved
    /// Not an outcome: how many suggestions were shown, the denominator for the outcomes.
    case shown
}

/// Integer counts by day, app bundle id and outcome, in one human-readable JSON file. Never holds text.
public final class OutcomeCounterStore {
    /// day (yyyy-MM-dd) -> bundle id -> outcome -> count
    public typealias Counts = [String: [String: [String: Int]]]

    public let fileURL: URL
    public private(set) var counts: Counts

    private let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    public init(fileURL: URL) {
        self.fileURL = fileURL
        counts = (try? JSONDecoder().decode(Counts.self, from: Data(contentsOf: fileURL))) ?? [:]
    }

    public func add(_ outcome: SuggestionOutcome, bundleID: String, count: Int = 1, on date: Date = Date(), improve: Bool = false) {
        guard count > 0 else { return }
        let key = improve ? "improve_" + outcome.rawValue : outcome.rawValue
        counts[dayFormatter.string(from: date), default: [:]][bundleID, default: [:]][key, default: 0] += count
        save()
    }

    public func total(_ outcome: SuggestionOutcome) -> Int {
        counts.values.flatMap(\.values).compactMap { $0[outcome.rawValue] }.reduce(0, +)
    }

    private func save() {
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(counts).write(to: fileURL, options: .atomic)
    }
}
