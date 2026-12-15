import WaCore

/// Keeps the grammar fix on an open card steady: a late AI rewrite of the same text must not replace it under the cursor.
public enum OpenCardHold {
    public static func ai(_ ai: [Diagnostic], heldFor cardFix: Diagnostic?) -> [Diagnostic] {
        guard let cardFix else { return ai }
        return ai.filter { $0.utf16End <= cardFix.utf16Start || cardFix.utf16End <= $0.utf16Start }
    }
}
