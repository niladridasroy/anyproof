import AppKit
import AnyProofKit
import WaCore

/// The blue layer: rewrites in the selected tone, offered once a sentence has no red suggestion left.
extension FieldAssistant {
    func receiveImprovement(_ result: AssistResult) {
        let guarded = result.rejectedName + result.rejectedHedge + result.rejectedDialect + result.rejectedNeighbour
            + result.rejectedProtectedToken
        if let bundleID { counters.add(.guardRejected, bundleID: bundleID, count: Int(guarded), improve: true) }
        guard Int(result.revision) == current?.revision else { return }
        improveAnsweredRevision = Int(result.revision)
        if case .completed = result.outcome,
           let diagnostics = eligible(CheckResult(revision: result.revision, diagnostics: result.diagnostics, rejectedSpans: 0, rejectedEdits: 0)) {
            improvementSuggestions = settledRewrites(sentenceCased(dictionary.keepingDictionaryWords(TokenLikeWordFilter.withoutTokens(withoutAccepted(diagnostics)))), improve: true)
                .map { ShownSuggestion(diagnostic: $0, isAI: true, isImprovement: true) }.filter { !dismissed.contains($0.dismissKey) }
        }
        redraw()
    }

    /// The tone blue uses: the selected one, or the catalog's fallback when the tones file no longer has it; nil is Off.
    var toneInUse: Tone? { settings.selectedTone == nil ? nil : tones.tone(named: settings.selectedTone) }

    /// Saves the tone (nil is Off) and re-runs the current field so blue comes from the new prompt.
    func applyTone(_ name: String?) {
        settings.selectedTone = name
        rerunCurrentFieldUncached()
    }

    func reloadTonesIfChanged() {
        if tones.reloadIfChanged() { rerunCurrentFieldUncached() }
    }

    /// Counts each distinct blue suggestion once, the first time it is on screen (the denominator for the outcome counts).
    func countShownImprovements(_ shown: [ShownSuggestion]) {
        guard let bundleID else { return }
        for suggestion in shown {
            let key = suggestion.dismissKey + "→" + (suggestion.diagnostic.edits.first?.replacement ?? "")
            guard countedImprovements.insert(key).inserted else { continue }
            counters.add(.shown, bundleID: bundleID, improve: true)
        }
        // shortcut: a plain cap instead of an LRU, upgrade if a day's distinct suggestions outgrow it and recount noticeably.
        if countedImprovements.count > 5_000 { countedImprovements.removeAll() }
    }
}
