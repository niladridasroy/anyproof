import Foundation
import WaCore

/// Decides which blue improvement suggestions may show beside the red correctness ones.
public enum ImprovementFilter {
    public static func visible(_ improvements: [Diagnostic], red: [Diagnostic], in text: String) -> [Diagnostic] {
        let units = Array(text.utf16)
        return improvements.filter { improvement in
            if improvement.edits.first?.replacement == improvement.original { return false }
            let sentence = SentenceFixMerger.sentenceRange(containing: Int(improvement.utf16Start), in: units)
            return !red.contains { Int($0.utf16Start) < sentence.upperBound && Int($0.utf16End) > sentence.lowerBound }
        }
    }
}
