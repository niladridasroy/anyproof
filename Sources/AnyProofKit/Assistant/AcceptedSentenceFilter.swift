import Foundation
import WaCore

/// Keeps the AI off sentences the user already accepted from it: without this, a model with no memory can offer to
/// undo its own accepted rewrite on the next pause, and swap the two wordings for ever.
public enum AcceptedSentenceFilter {
    public static func withoutAccepted(_ diagnostics: [Diagnostic], accepted: Set<String>) -> [Diagnostic] {
        guard !accepted.isEmpty else { return diagnostics }
        // Containment, not equality: a rewrite that fixes casing ("i went home. we ate pizza") can split into sentences.
        return diagnostics.filter { diagnostic in
            let sentence = diagnostic.original.trimmingCharacters(in: .whitespacesAndNewlines)
            return !accepted.contains { $0.contains(sentence) }
        }
    }
}
