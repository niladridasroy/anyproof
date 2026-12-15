import WaCore

/// Keeps grammar fixes on an open card or list steady: a late AI rewrite of the same text must not replace them while read.
public enum OpenCardHold {
    public static func ai(_ ai: [Diagnostic], heldFor fixes: [Diagnostic]) -> [Diagnostic] {
        ai.filter { rewrite in fixes.allSatisfy { rewrite.utf16End <= $0.utf16Start || $0.utf16End <= rewrite.utf16Start } }
    }
}
