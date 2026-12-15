import AppKit
import AnyProofKit
import WaCore

private let aiChoices: [SuggestionCard.Choice] = [.accept, .dismiss, .noBetter, .changedMeaning, .reportIssue]
/// Slack around the underline and card so the mouse can cross the gap between them without closing the card.
private let hoverMargin: CGFloat = 8

/// The card, the user's choice, the guarded replacement and the 10-second watch on an accepted AI sentence.
extension FieldAssistant {
    /// Opens the card when the caret sits inside an underlined suggestion.
    func openCard(at selection: CFRange?) {
        guard let selection, selection.length == 0 else { return hideCard() }
        let hit = placedSuggestions.first {
            $0.suggestion.range.location <= selection.location && selection.location <= $0.suggestion.range.location + $0.suggestion.range.length
        }
        guard let hit else {
            hideCard()
            cardSuggestion = nil
            return
        }
        showCard(hit.suggestion, rects: hit.rects)
    }

    // A rewrite held back for the card's grammar fix is drawn again once the card closes.
    private func hideCard() {
        guard card.isShowing else { return }
        card.hide()
        redraw()
    }

    /// Opens the card for the underline under the mouse; closes it once the mouse leaves both the underline and the card.
    func hover(at point: NSPoint) {
        // While the list of all fixes is open, hovering an underline must not open a card over it.
        guard !list.isShowing else { return }
        if card.isShowing, let cardAnchor,
           OverlayController.toCocoa(cardAnchor).union(card.frame).insetBy(dx: -hoverMargin, dy: -hoverMargin).contains(point) { return }
        let hit = placedSuggestions.first { $0.rects.contains { OverlayController.toCocoa($0).contains(point) } }
        guard let hit else {
            if card.isShowing {
                card.hide()
                redraw()
            }
            cardSuggestion = nil
            return
        }
        showCard(hit.suggestion, rects: hit.rects)
    }

    private func showCard(_ hit: ShownSuggestion, rects: [CGRect]) {
        guard let first = rects.first else { return }
        if card.isShowing, cardSuggestion?.diagnostic == hit.diagnostic { return }
        let anchor = rects.dropFirst().reduce(first) { $0.union($1) }
        cardSuggestion = hit
        cardAnchor = anchor
        let shown = shownText(for: hit)
        let choices = choices(for: hit)
        card.show(text: shown.text, original: hit.diagnostic.edits.first?.replacement.isEmpty == false ? hit.diagnostic.edits.first?.original : nil,
                  detail: shown.detail, below: anchor, choices: choices) { [weak self] choice in
            Task { @MainActor in await self?.choose(choice, for: hit) }
        }
        redraw()
    }

    /// What a card or list row shows: the explanation, and the text a click accepts.
    private func shownText(for suggestion: ShownSuggestion) -> (detail: String, text: String) {
        let edit = suggestion.diagnostic.edits.first
        let text = edit.map { $0.replacement.isEmpty ? "Delete \u{201C}\($0.original)\u{201D}" : $0.replacement } ?? ""
        if suggestion.isImprovement { return (toneInUse?.name ?? "", text) }
        return (suggestion.isAI ? "Rewrite" : suggestion.diagnostic.message, text)
    }

    /// The tick's list: red fixes then blue improvements, each in text order; a click accepts one, and Resolve all and
    /// Dismiss all act on both.
    func openList() {
        let suggestions = placedSuggestions.map(\.suggestion)
            .sorted { ($0.isImprovement ? 1 : 0, $0.range.location) < ($1.isImprovement ? 1 : 0, $1.range.location) }
        guard !suggestions.isEmpty else { return }
        let red = suggestions.filter { !$0.isImprovement }
        // Where a rewrite touches the same words as a fix, Resolve all keeps the fix: it corrects a mistake.
        let resolvable = red + suggestions.filter { rewrite in
            rewrite.isImprovement && !red.contains { fix in
                fix.range.location < rewrite.range.location + rewrite.range.length
                    && rewrite.range.location < fix.range.location + fix.range.length
            }
        }
        let toneNames = tones.tones.map(\.name)
        card.hide()
        cardSuggestion = nil
        listedGrammarFixes = suggestions.filter { !$0.isAI }.map(\.diagnostic)
        list.show(items: suggestions.map { suggestion in
            let shown = shownText(for: suggestion)
            return SuggestionList.Item(detail: shown.detail, text: shown.text, choices: choices(for: suggestion),
                                       isImprovement: suggestion.isImprovement)
        }, above: indicator.frame, tones: toneNames, selectedTone: toneInUse?.name, onTone: { [weak self] name in
            self?.applyTone(name)
        }, resolvableCount: resolvable.count, onPick: { [weak self] index, choice in
            Task { @MainActor in
                await self?.choose(choice, for: suggestions[index])
                // A dismiss keeps the list open on what is left; choose() closes it when nothing remains.
                if choice != .accept, self?.placedSuggestions.isEmpty == false { self?.openList() }
            }
        }, onResolveAll: { [weak self] in
            Task { @MainActor in await self?.resolveAll(resolvable) }
        }, onDismissAll: { [weak self] in
            self?.dismissAll(suggestions)
        })
    }

    /// Hides every listed fix for as long as the app runs. Not counted: a bulk dismiss is no verdict on each one.
    private func dismissAll(_ suggestions: [ShownSuggestion]) {
        let keys = Set(suggestions.map(\.dismissKey))
        dismissed.formUnion(keys)
        aiSuggestions.removeAll { keys.contains($0.dismissKey) }
        grammarSuggestions.removeAll { keys.contains($0.dismissKey) }
        redraw()
    }

    /// Accepts from the end of the text backwards, so each fix leaves the offsets of the ones before it unchanged.
    /// Every fix still goes through the full guarded replacement; one that is refused is skipped.
    private func resolveAll(_ suggestions: [ShownSuggestion]) async {
        guard let bundleID else { return }
        var applyBefore = Int.max
        for suggestion in suggestions.sorted(by: { $0.range.location > $1.range.location })
        where suggestion.range.location + suggestion.range.length <= applyBefore {
            await accept(suggestion, bundleID: bundleID)
            applyBefore = suggestion.range.location
        }
    }

    private func choices(for suggestion: ShownSuggestion) -> [SuggestionCard.Choice] {
        if suggestion.isAI { return aiChoices }
        return suggestion.dictionaryWord == nil ? [.accept, .dismiss, .reportIssue] : [.accept, .dismiss, .addToDictionary, .reportIssue]
    }

    private func choose(_ choice: SuggestionCard.Choice, for suggestion: ShownSuggestion) async {
        cardSuggestion = nil
        guard let bundleID else { return }
        if choice == .accept { return await accept(suggestion, bundleID: bundleID) }
        if choice == .reportIssue { return report(suggestion) }
        if choice == .addToDictionary, let word = suggestion.dictionaryWord {
            try? dictionary.add(word)
            // Cached results still hold the word's flag, so the field is checked again from scratch.
            return rerunCurrentFieldUncached()
        }
        dismissed.insert(suggestion.dismissKey)
        if suggestion.isAI {
            let outcome: SuggestionOutcome = switch choice {
            case .noBetter: .dismissedNoBetter
            case .changedMeaning: .meaningError
            default: .dismissedWrong
            }
            counters.add(outcome, bundleID: bundleID, improve: suggestion.isImprovement)
        }
        aiSuggestions.removeAll { $0.dismissKey == suggestion.dismissKey }
        grammarSuggestions.removeAll { $0.dismissKey == suggestion.dismissKey }
        improvementSuggestions.removeAll { $0.dismissKey == suggestion.dismissKey }
        redraw()
    }

    /// Opens a prefilled GitHub issue about one suggestion; the suggestion stays where it is.
    private func report(_ suggestion: ShownSuggestion) {
        let units = Array((current?.text ?? "").utf16)
        let sentence = SentenceFixMerger.sentenceRange(containing: suggestion.range.location, in: units)
        let shown = shownText(for: suggestion)
        let model = settings.connectionInUse.map { "\($0.name) (\($0.model))" } ?? "none"
        let source = suggestion.isAI ? "AI \(suggestion.isImprovement ? "improvement" : "rewrite"), model \(model)"
            : "Grammar check, rule \(suggestion.diagnostic.ruleId ?? "unknown")"
        let body = IssueReport.suggestionBody(sentence: String(utf16CodeUnits: Array(units[sentence]), count: sentence.count),
                                              underlined: suggestion.diagnostic.edits.first?.original ?? suggestion.diagnostic.original,
                                              suggested: shown.text, explanation: shown.detail, source: source,
                                              app: app?.localizedName ?? bundleID ?? "unknown", environment: IssueReport.environment)
        if let url = IssueReport.url(title: "Suggestion: \(shown.detail.isEmpty ? "improvement" : shown.detail)", body: body) { NSWorkspace.shared.open(url) }
    }

    /// The guarded replacement: every precondition is re-checked right before the paste, which never sends.
    private func accept(_ suggestion: ShownSuggestion, bundleID: String) async {
        guard let edit = suggestion.diagnostic.edits.first, let app, let current, let element = tracker?.focusedElement,
              CFEqual(element, current.identity.element),
              case .success(let fresh) = reader.read(element, bundleID: bundleID), fresh.text == current.text else {
            lastAcceptOutcome = "field_changed_before_accept"
            return submit()
        }
        hideAll()
        var keys = KeySynth(targetBundleID: bundleID)
        keys.targetPID = app.processIdentifier
        keys.deliversThroughSystem = bundleID == "net.whatsapp.WhatsApp"
        keys.focusGuard = { [weak self] in self?.tracker?.focusedElement.map { CFEqual($0, element) } ?? false }
        let executor = ReplaceExecutor(preconditions: ReplacePreconditions(reader: reader, bundleID: bundleID), keys: keys)
        let range = CFRange(location: Int(edit.utf16Start), length: Int(edit.utf16End - edit.utf16Start))
        let changed = MinimalReplacement.narrowed(range: range, original: edit.original, replacement: edit.replacement)
        let request = ReplaceRequest(snapshot: fresh, range: changed.range, expected: changed.original, replacement: changed.replacement)
        let caretBefore = AX.selectedRange(element)
        replacing = true
        let (outcome, _) = await executor.replace(request, path: .paste)
        replacing = false
        lastAcceptOutcome = outcome.code
        if case .confirmed = outcome {} else {
            recordAcceptFailure(outcome.code, request: request, element: element, bundleID: bundleID)
            // A refused Accept must not leave the user's text selected.
            if let caretBefore { _ = AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, AX.rangeValue(caretBefore)) }
        }
        if case .confirmed = outcome {
            observeWatches(request.expectedResult, element: element, byAssistant: true)
            if suggestion.isAI {
                rememberAccepted(edit.replacement, in: element)
                watches.append((AcceptedSentenceWatch(text: request.expectedResult, start: range.location,
                                                      length: (edit.replacement as NSString).length, verifiedAt: Clock.now()),
                                element, bundleID, suggestion.isImprovement))
            }
        }
        submit()
        // An Accept that changed nothing leaves the text as it was, so submit() skips it; the hidden suggestions come back.
        if case .confirmed = outcome {} else { redraw() }
    }

    /// Numbers only, never text: the code, the requested range, what the app actually selected, and how far the
    /// selected text sits from the requested range in the value, so a selection/value offset mismatch can be seen.
    private func recordAcceptFailure(_ code: String, request: ReplaceRequest, element: AXUIElement, bundleID: String) {
        guard diagnosticFiles.enabled else { return }
        let selected = AX.selectedRange(element)
        let selectedText = AX.string(element, kAXSelectedTextAttribute) ?? ""
        let value = request.snapshot.text as NSString
        let window = NSRange(location: max(0, request.range.location - 8), length: 0)
        let searchEnd = min(value.length, request.range.location + request.range.length + 8)
        let found = selectedText.isEmpty ? NSNotFound
            : value.range(of: selectedText, range: NSRange(location: window.location, length: searchEnd - window.location)).location
        let drift = found == NSNotFound ? "none" : String(found - request.range.location)
        let end = request.range.location + request.range.length
        let endsAtLineBreak = end >= value.length || [10, 13].contains(value.character(at: end))
        var result = "unread"
        if case .success(let fresh) = reader.read(element, bundleID: bundleID),
           case .unconfirmed(let prefix, let suffix, let delta) = ReplaceExecutor.unconfirmed(
               expected: Array(request.expectedResult.utf16), observed: Array(fresh.text.utf16)) {
            result = "\(prefix)/\(suffix)/\(delta)"
        }
        let line = "outcome=\(code) app=\(bundleID) loc=\(request.range.location) len=\(request.range.length) "
            + "sel_loc=\(selected?.location ?? -1) sel_len=\(selected?.length ?? -1) selected_text_drift=\(drift) value_len=\(value.length) "
            + "ends_at_line_break=\(endsAtLineBreak) prefix/suffix/delta=\(result)\n"
        diagnosticFiles.write(line, to: .lastAcceptFailure)
    }

    /// A new field value for every watched sentence; our own replacements move them but never count as the user's edit.
    func observeWatches(_ text: String, element: AXUIElement, byAssistant: Bool) {
        var ended: [(AcceptedSentenceWatch.Verdict, String, Bool)] = []
        watches = watches.compactMap { watched in
            var watched = watched
            guard CFEqual(watched.element, element) else {
                ended.append((.unobserved, watched.bundleID, watched.improve))
                return nil
            }
            if let verdict = watched.state.observe(text, byAssistant: byAssistant) {
                ended.append((verdict, watched.bundleID, watched.improve))
                return nil
            }
            return watched
        }
        for (verdict, bundleID, improve) in ended { count(verdict, bundleID: bundleID, improve: improve) }
    }

    func expireWatches() {
        let now = Clock.now()
        watches.removeAll { watched in
            guard let verdict = watched.state.expire(now: now) else { return false }
            count(verdict, bundleID: watched.bundleID, improve: watched.improve)
            return true
        }
    }

    func endWatches(_ verdict: AcceptedSentenceWatch.Verdict) {
        for watched in watches { count(verdict, bundleID: watched.bundleID, improve: watched.improve) }
        watches = []
    }

    private func count(_ verdict: AcceptedSentenceWatch.Verdict, bundleID: String, improve: Bool) {
        let outcome: SuggestionOutcome = switch verdict {
        case .unchanged: .acceptedUnchanged
        case .edited: .acceptedThenEdited
        case .unobserved: .unobserved
        }
        counters.add(outcome, bundleID: bundleID, improve: improve)
    }
}
