import AppKit
import AnyProofKit
import WaCore

/// Fields whose last finished results are kept in memory, so returning to an unchanged field shows them at once.
private let cachedFieldsKept = 8
private let latencyRevisionsKept = 50
private let latencyLinesKept = 200

/// Result caching, sentence settling and the draw record and corner tick that follow each redraw.
extension FieldAssistant {
    /// Keeps what the field shows for a later return to the same text, marked complete once red and blue have both answered.
    func stashResults() {
        guard let current else { return }
        let redDone = (assist == nil ? grammarReleasedRevision : redAnsweredRevision) == current.revision
        let blueDone = improve == nil || improveAnsweredRevision == current.revision
        resultCache.removeAll { CFEqual($0.element, current.identity.element) }
        resultCache.append((current.identity.element, current.text, aiSuggestions, grammarSuggestions, improvementSuggestions,
                            heldRange, redDone && blueDone))
        if resultCache.count > cachedFieldsKept { resultCache.removeFirst() }
    }

    func rememberAccepted(_ sentence: String, in element: AXUIElement) {
        var sentences = acceptedSentences.first { CFEqual($0.element, element) }?.sentences ?? []
        sentences.insert(sentence.trimmingCharacters(in: .whitespacesAndNewlines))
        acceptedSentences.removeAll { CFEqual($0.element, element) }
        acceptedSentences.append((element, sentences))
        if acceptedSentences.count > cachedFieldsKept { acceptedSentences.removeFirst() }
    }

    func withoutAccepted(_ diagnostics: [Diagnostic]) -> [Diagnostic] {
        guard let element = current?.identity.element,
              let sentences = acceptedSentences.first(where: { CFEqual($0.element, element) })?.sentences else { return diagnostics }
        return AcceptedSentenceFilter.withoutAccepted(diagnostics, accepted: sentences)
    }

    func carried(_ suggestions: [ShownSuggestion], from old: String, to new: String) -> [ShownSuggestion] {
        guard let first = suggestions.first else { return [] }
        return TextChangeShift.shift(suggestions.map(\.diagnostic), from: old, to: new)
            .map { ShownSuggestion(diagnostic: $0, isAI: first.isAI, isImprovement: first.isImprovement) }
    }

    /// Re-checks the sentence a fix corrects until nothing changes, so one Accept reaches the final sentence.
    /// Nil when the settled sentence fails the recheck against the original: the whole fix is dropped.
    func settled(_ diagnostic: Diagnostic, in text: String) -> Diagnostic? {
        guard let edit = diagnostic.edits.first else { return diagnostic }
        let source = text as NSString
        let sentence = SentenceFixMerger.sentenceRange(containing: Int(diagnostic.utf16Start), in: Array(text.utf16))
        guard Int(edit.utf16Start) >= sentence.lowerBound, Int(edit.utf16End) <= sentence.upperBound else { return diagnostic }
        let original = source.substring(with: NSRange(location: sentence.lowerBound, length: sentence.count))
        let corrected = source.substring(with: NSRange(location: sentence.lowerBound, length: Int(edit.utf16Start) - sentence.lowerBound))
            + edit.replacement + source.substring(with: NSRange(location: Int(edit.utf16End), length: sentence.upperBound - Int(edit.utf16End)))
        let final = settleSentence(corrected)
        guard final != corrected else { return diagnostic }
        guard settledRewriteIsFaithful(original: original, rewrite: final) else { return nil }
        let start = UInt32(sentence.lowerBound), end = UInt32(sentence.upperBound)
        return Diagnostic(utf16Start: start, utf16End: end, original: original, kind: diagnostic.kind, message: diagnostic.message,
                          edits: [TextEdit(utf16Start: start, utf16End: end, original: original, replacement: final)],
                          ruleId: diagnostic.ruleId)
    }

    /// Grammar fixes (never spelling) applied to a corrected sentence until it stops changing.
    func settleSentence(_ sentence: String) -> String {
        GrammarFixpoint.settle(sentence) { [sentenceChecker] candidate in
            sentenceChecker.check(text: candidate, revision: 0).diagnostics.map { found in
                var cased = found
                cased.edits = found.edits.map { SentenceStartCasing.apply($0, in: candidate) }
                return cased
            }
        }
    }

    /// An AI rewrite can still carry a grammar slip ("Me and he went"); it is settled before it is shown, so
    /// Accept gives the final sentence. A rewrite that settles back to the original text is dropped.
    /// AI rewrites after the grammar settle. A rewrite the settle changed is rechecked against the original sentence
    /// (protected tokens, every guard, negation); one that fails is dropped whole and counted as guard-rejected.
    func settledRewrites(_ diagnostics: [Diagnostic], improve: Bool) -> [Diagnostic] {
        diagnostics.compactMap { diagnostic in
            var settled = diagnostic
            var failedRecheck = false
            settled.edits = diagnostic.edits.map { edit in
                var final = edit
                final.replacement = settleSentence(edit.replacement)
                if final.replacement != edit.replacement, !settledRewriteIsFaithful(original: edit.original, rewrite: final.replacement) {
                    failedRecheck = true
                }
                return final
            }
            if failedRecheck {
                if let bundleID { counters.add(.guardRejected, bundleID: bundleID, improve: improve) }
                return nil
            }
            return settled.edits.first.map { $0.replacement == $0.original } == true ? nil : settled
        }
    }

    func sentenceCased(_ diagnostics: [Diagnostic]) -> [Diagnostic] {
        guard let text = current?.text else { return diagnostics }
        return diagnostics.map { diagnostic in
            var cased = diagnostic
            cased.edits = diagnostic.edits.map { SentenceStartCasing.apply($0, in: text) }
            return cased
        }
    }

    /// Spinner while the current text's checks run (grammar, or the AI it waits for); then a red tick if any red
    /// suggestion is underlined, a blue one if only improvements are, a green one if nothing is.
    func updateIndicator() {
        guard let current, NSWorkspace.shared.frontmostApplication?.processIdentifier == current.identity.pid,
              let visible = AX.visibleFrame(current.identity.element) else { return indicator.hide() }
        let state: WorkingIndicator.State = grammarReleasedRevision != current.revision ? .working
            : placedSuggestions.contains { !$0.suggestion.isImprovement } ? .suggestions
            : placedSuggestions.isEmpty ? .clean : .improvements
        indicator.show(state, in: visible)
        recordIndicator(state, current)
    }

    /// Counts and states only, never text: the last indicator changes, for diagnosing a stuck tick.
    private func recordIndicator(_ state: WorkingIndicator.State, _ current: TextSnapshot) {
        let sameFocus = tracker?.focusedElement.map { CFEqual($0, current.identity.element) } ?? false
        let counts = tracker?.counts ?? [:]
        let line = "app=\(bundleID ?? "none") state=\(state) rev=\(current.revision) released=\(grammarReleasedRevision ?? -1) "
            + "value_len=\(current.utf16Length) same_focus=\(sameFocus) value_events=\(counts[.valueChanged] ?? 0) "
            + "selection_events=\(counts[.selectionChanged] ?? 0) focus_events=\(counts[.focusChanged] ?? 0)"
        guard line != indicatorTrace.last else { return }
        indicatorTrace = Array((indicatorTrace + [line]).suffix(40))
        try? (indicatorTrace.joined(separator: "\n") + "\n").write(
            to: counters.fileURL.deletingLastPathComponent().appendingPathComponent("indicator-trace.txt"), atomically: true, encoding: .utf8)
    }

    /// One line of numbers and codes, never text, describing the last draw: what was there to show, what could be
    /// placed, why the first unplaced one failed and where the first placed one landed against the field's frame.
    /// Written only when it changes, so a field that never draws can be diagnosed.
    func recordDraw(_ snapshot: TextSnapshot, shown: [ShownSuggestion], placed: [(suggestion: ShownSuggestion, rects: [CGRect])],
                            gate: ResultGate.Rejection?) {
        func box(_ rect: CGRect?) -> String {
            rect.map { "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width))x\(Int($0.height))" } ?? "none"
        }
        let unplaced = shown.first { candidate in !placed.contains { $0.suggestion.diagnostic == candidate.diagnostic } }
        let reasons = unplaced.map { suggestion in
            [StrategyID.boundsForRange, .childElement].map { strategy -> String in
                switch resolver.resolve(strategy, range: suggestion.range, snapshot: snapshot) {
                case .rects(let found): return "\(strategy.rawValue)=rects\(found.count)"
                case .unsupported(let code): return "\(strategy.rawValue)=\(code)"
                }
            }.joined(separator: ",")
        } ?? "none"
        let lines = snapshot.text.components(separatedBy: "\n").count
        let line = "app=\(bundleID ?? "none") role=\(snapshot.identity.role) value_len=\(snapshot.utf16Length) lines=\(lines) "
            + "grammar=\(grammarSuggestions.count) ai=\(aiSuggestions.count) shown=\(shown.count) placed=\(placed.count) "
            + "gate=\(gate?.rawValue ?? "pass") unplaced_reason=\(reasons) first_rect=\(box(placed.first?.rects.first)) "
            + "field=\(box(AX.frame(snapshot.identity.element))) visible=\(box(AX.visibleFrame(snapshot.identity.element)))\n"
        guard line != lastDrawRecord else { return }
        lastDrawRecord = line
        try? line.write(to: counters.fileURL.deletingLastPathComponent().appendingPathComponent("last-draw.txt"),
                        atomically: true, encoding: .utf8)
    }

    func stampEditStart(revision: Int) {
        editStartTimes[revision] = ContinuousClock.now
        editStartTimes = editStartTimes.filter { $0.key > revision - latencyRevisionsKept }
        editToRedMs = editToRedMs.filter { $0.key > revision - latencyRevisionsKept }
    }

    func redrawForFreshResult() {
        redrawingForFreshResult = true
        redraw()
        redrawingForFreshResult = false
    }

    /// Only a redraw caused by a result for this revision counts, so suggestions carried over from the previous text do not read as instant.
    func noteFirstRedPlaced(_ redPlaced: Bool, revision: Int) {
        guard redrawingForFreshResult, redPlaced, editToRedMs[revision] == nil, let start = editStartTimes[revision] else { return }
        editToRedMs[revision] = Self.milliseconds(since: start)
    }

    /// Numbers only, never text: one line per answered revision, the whole list rewritten like the indicator trace.
    func recordLatency(_ result: AssistResult) {
        let revision = Int(result.revision)
        let record = LatencyRecord(
            revision: revision, editToRedMs: editToRedMs[revision],
            editToAIMs: editStartTimes[revision].map { Self.milliseconds(since: $0) }, providerMs: Int(result.providerMs),
            sentencesSent: Int(result.sentencesSent), sentencesReused: 0)
        let file = counters.fileURL.deletingLastPathComponent().appendingPathComponent("latency-trace.txt")
        // Loaded once so a baseline collected across restarts is not wiped by the first result of a launch.
        let earlier = latencyTrace ?? ((try? String(contentsOf: file, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? [])
        let kept = Array((earlier + [record.line]).suffix(latencyLinesKept))
        latencyTrace = kept
        try? (kept.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let elapsed = ContinuousClock.now - start
        return Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
    }
}
