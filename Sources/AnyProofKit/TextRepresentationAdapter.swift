import Foundation
import WaCore

/// Host-side validation of one UTF-16 range against the exact analysed snapshot. Ranges are never clamped or repaired.
public enum EditRangeValidator {
    public enum Rejection: String {
        case outOfBounds = "range_out_of_bounds"
        case splitsSurrogatePair = "range_splits_surrogate"
        case originalMismatch = "range_original_mismatch"
        case emptyNoOp = "range_empty_no_op"
    }

    public static func validate(_ text: String, start: UInt32, end: UInt32, original: String, replacement: String?) -> Rejection? {
        let units = Array(text.utf16)
        let (start, end) = (Int(start), Int(end))
        guard start <= end, end <= units.count else { return .outOfBounds }
        if splits(units, start) || splits(units, end) { return .splitsSurrogatePair }
        if start == end, replacement?.isEmpty == true { return .emptyNoOp }
        guard Array(units[start..<end]) == Array(original.utf16) else { return .originalMismatch }
        return nil
    }

    private static func splits(_ units: [UInt16], _ index: Int) -> Bool {
        index > 0 && index < units.count && UTF16.isTrailSurrogate(units[index]) && UTF16.isLeadSurrogate(units[index - 1])
    }
}

/// Turns a core result into what the host may show and offer: every diagnostic and every edit is validated against
/// the analysed snapshot, and dropped if it ends beyond or crosses the app's first unresolved offset (Slack emoji).
public enum TextRepresentationAdapter {
    public struct Eligible {
        public let diagnostics: [Diagnostic]
        public let rejectedDiagnosticsByPolicy: Int
        public let rejectedEditsByPolicy: Int
        public let rejectedByValidation: Int
    }

    public static func filter(_ result: CheckResult, analysedText: String, unresolvedFrom: Int?) -> Eligible {
        var kept: [Diagnostic] = []
        var (diagnosticsByPolicy, editsByPolicy, byValidation) = (0, 0, 0)
        for diagnostic in result.diagnostics {
            guard EditRangeValidator.validate(analysedText, start: diagnostic.utf16Start, end: diagnostic.utf16End,
                                              original: diagnostic.original, replacement: nil) == nil else {
                byValidation += 1
                continue
            }
            guard UnresolvedTextPolicy.allows(rangeEnd: Int(diagnostic.utf16End), unresolvedFrom: unresolvedFrom) else {
                diagnosticsByPolicy += 1
                editsByPolicy += diagnostic.edits.count
                continue
            }
            var edits: [TextEdit] = []
            for edit in diagnostic.edits {
                if EditRangeValidator.validate(analysedText, start: edit.utf16Start, end: edit.utf16End,
                                               original: edit.original, replacement: edit.replacement) != nil {
                    byValidation += 1
                } else if !UnresolvedTextPolicy.allows(rangeEnd: Int(edit.utf16End), unresolvedFrom: unresolvedFrom) {
                    editsByPolicy += 1
                } else {
                    edits.append(edit)
                }
            }
            kept.append(Diagnostic(utf16Start: diagnostic.utf16Start, utf16End: diagnostic.utf16End, original: diagnostic.original,
                                   kind: diagnostic.kind, message: diagnostic.message, edits: edits, ruleId: diagnostic.ruleId))
        }
        return Eligible(diagnostics: kept, rejectedDiagnosticsByPolicy: diagnosticsByPolicy,
                        rejectedEditsByPolicy: editsByPolicy, rejectedByValidation: byValidation)
    }
}
