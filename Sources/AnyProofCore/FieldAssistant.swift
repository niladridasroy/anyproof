import AppKit
import AnyProofKit
import WaCore

private let messagingIdleMs: UInt32 = 1_000
private let typingDebounceMs: UInt32 = 500
private let analysedSnapshotsKept = 50
/// Longest wait for the AI before grammar fixes show on their own (covers the 1 s messaging idle plus generation).
private let grammarWaitSeconds = 4.0
private let textRoles: Set<String> = ["AXTextArea", "AXTextField", "AXComboBox"]

/// One underlined suggestion in the current snapshot.
struct ShownSuggestion {
    let diagnostic: Diagnostic
    let isAI: Bool
    var isImprovement = false
    /// The one misspelling inside a grammar fix, offered for the dictionary; nil when there are none or several.
    var dictionaryWord: String?
    var range: CFRange { CFRange(location: Int(diagnostic.utf16Start), length: Int(diagnostic.utf16End - diagnostic.utf16Start)) }
    /// Memory-only key that keeps a dismissed suggestion from coming back while the app runs.
    var dismissKey: String { "\(diagnostic.ruleId ?? (isImprovement ? "improve" : "ai"))|\(diagnostic.original)" }
}

/// Follows the focused text field of the frontmost app and runs grammar plus general-text AI on it, through the
/// result gate, range filter, geometry, overlay and guarded replacement. Text stays in memory; only counts are stored.
@MainActor
final class FieldAssistant {
    let settings: AppSettings
    let counters: OutcomeCounterStore
    let diagnosticFiles: DiagnosticFiles
    let tones: ToneCatalog
    let dictionary: PersonalDictionary
    private(set) var provider: AssistProvider?
    private var tonedProvider: (String) -> AssistProvider? = { _ in nil }
    let reader = SnapshotReader()
    lazy var resolver = GeometryResolver(reader: reader)
    lazy var overlay = OverlayController(currentRevision: { [unowned self] in self.verifiedRevision() },
                                         currentElement: { [unowned self] in self.frontmostFocusedElement() })
    let card = SuggestionCard()
    /// Synchronous Harper, for re-checking a corrected sentence until it stops changing.
    private(set) var sentenceChecker: GrammarChecker
    let indicator = WorkingIndicator()
    let list = SuggestionList()

    private(set) var app: NSRunningApplication?
    var tracker: FocusTracker?
    private lazy var grammar = makeGrammarSession()
    private(set) var assist: AssistSession?
    /// The blue layer: the same text sent with the selected tone's prompt; nil when the tone is Off or no model is available.
    private(set) var improve: AssistSession?
    private(set) var current: TextSnapshot?
    private var analysed: [Int: TextSnapshot] = [:]
    var grammarSuggestions: [ShownSuggestion] = []
    var aiSuggestions: [ShownSuggestion] = []
    var improvementSuggestions: [ShownSuggestion] = []
    /// Set when an AI request found the key missing or rejected; the menu shows it until the model is re-applied.
    var keyRejected = false
    var dismissed: Set<String> = []
    var cardSuggestion: ShownSuggestion?
    var cardAnchor: CGRect?
    /// Each drawn suggestion's line rects (Quartz), refreshed on every redraw, for hover hit-testing.
    var placedSuggestions: [(suggestion: ShownSuggestion, rects: [CGRect])] = []
    /// Every accepted AI sentence still inside its 10 s window; several can be open at once.
    var watches: [(state: AcceptedSentenceWatch, element: AXUIElement, bundleID: String, improve: Bool)] = []
    var replacing = false
    /// Blue suggestions already counted as shown, in memory only, so each counts once however often it is redrawn.
    var countedImprovements: Set<String> = []
    var lastDrawRecord: String?
    var indicatorTrace: [String] = []
    var latencyTrace: [String]?
    var editStartTimes: [Int: ContinuousClock.Instant] = [:]
    var editToRedMs: [Int: Int] = [:]
    var redrawingForFreshResult = false
    /// The last Accept's result code (an identifier, never text), shown in the menu so a refused Accept is visible.
    var lastAcceptOutcome: String?
    /// The revision whose grammar fixes may show: once the AI has answered for it, or after `grammarWaitSeconds`.
    var grammarReleasedRevision: Int?
    /// The revision the AI has actually answered; blue waits for this, never for the grammar timeout.
    var redAnsweredRevision: Int?
    /// The revision the blue layer has answered, so a field left before blue arrived is not cached as finished.
    var improveAnsweredRevision: Int?
    /// The edited sentence(s), whose grammar fixes wait for the AI; nil holds the whole field (a field just focused).
    var heldRange: Range<Int>?
    /// Finished results per field, in memory only; reused when the field comes back with exactly the same text.
    var resultCache: [(element: AXUIElement, text: String, ai: [ShownSuggestion], grammar: [ShownSuggestion],
                               improve: [ShownSuggestion], held: Range<Int>?, complete: Bool)] = []
    /// Sentences accepted from the AI, per text box, in memory only: neither AI layer suggests on them again.
    var acceptedSentences: [(element: AXUIElement, sentences: Set<String>)] = []

    init(settings: AppSettings, counters: OutcomeCounterStore, provider: AssistProvider?, tones: ToneCatalog,
         dictionary: PersonalDictionary) {
        self.settings = settings
        self.counters = counters
        diagnosticFiles = DiagnosticFiles(folder: counters.fileURL.deletingLastPathComponent(), enabled: settings.diagnosticTraces)
        self.tones = tones
        self.dictionary = dictionary
        sentenceChecker = GrammarChecker.withVariant(variant: settings.englishVariant)
        self.provider = provider
        indicator.onClick = { [weak self] in self?.openList() }
    }

    var bundleID: String? { app?.bundleIdentifier }

    // MARK: - App and field tracking

    func activate(_ application: NSRunningApplication?) {
        // Opening our own menu must not drop the field the user is working in; our own setup window, though, is
        // where the user is now typing, so the previous app is let go.
        if application?.bundleIdentifier == Bundle.main.bundleIdentifier {
            if NSApp.activationPolicy() == .regular { detach() }
            return
        }
        detach()
        guard let application, let bundleID = application.bundleIdentifier,
              !SnapshotReader.deniedBundles.contains(bundleID), settings.isEnabled(for: bundleID), AXIsProcessTrusted() else { return }
        let appElement = AXUIElementCreateApplication(application.processIdentifier)
        // Electron apps expose their text only once asked; Chrome needs the older attribute.
        if AX.setBool(appElement, "AXManualAccessibility", true) != .success, bundleID == "com.google.Chrome" {
            _ = AX.setBool(appElement, "AXEnhancedUserInterface", true)
        }
        let tracker = FocusTracker(pid: application.processIdentifier)
        tracker.onEvent = { [unowned self] event in self.handle(event) }
        guard tracker.start() == .success else { return }
        app = application
        self.tracker = tracker
        focusChanged()
    }

    func detach() {
        indicator.hide()
        stashResults()
        endWatches(.unobserved)
        hideAll()
        tracker?.stop()
        tracker = nil
        assist?.shutdown()
        assist = nil
        improve?.shutdown()
        improve = nil
        app = nil
        current = nil
        analysed = [:]
    }

    /// Re-applies the menu controls to the frontmost app.
    func refresh() { activate(NSWorkspace.shared.frontmostApplication) }

    private func makeGrammarSession() -> ProofreadSession {
        ProofreadSession.withVariant(listener: MainQueueListener { [weak self] result, _ in self?.receiveGrammar(result) },
                                     variant: settings.englishVariant)
    }

    /// Rebuilds both grammar checkers for the variant now in settings and checks the current field again.
    func useEnglishVariant() {
        grammar.shutdown()
        grammar = makeGrammarSession()
        sentenceChecker = GrammarChecker.withVariant(variant: settings.englishVariant)
        rerunCurrentFieldUncached()
    }

    func shutdown() {
        detach()
        grammar.shutdown()
    }

    /// Run on the app's half-second timer. Picks up a text box the app added or swapped without a focus
    /// notification (Electron apps after switching in, Slack chat switches), and typing that arrived without a
    /// value notification; an unchanged field costs one read and no check.
    func resyncFocus() {
        guard let tracker, !replacing, !settings.paused else { return }
        if tracker.refocusIfChanged() { return }
        if tracker.focusedElement != nil { submit() }
    }

    private func handle(_ event: FocusEvent) {
        defer { overlay.audit() }
        switch event.kind {
        case .focusChanged, .appActivated: focusChanged()
        case .valueChanged: submit()
        case .selectionChanged: selectionChanged()
        }
    }

    private func focusChanged() {
        let element = tracker?.focusedElement
        // Our own card and menu never move focus, so the same field keeps its AI session and accepted-sentence watch.
        if let element, let current, CFEqual(element, current.identity.element) { return submit() }
        stashResults()
        endWatches(.unobserved)
        hideAll()
        assist?.shutdown()
        assist = nil
        improve?.shutdown()
        improve = nil
        current = nil
        guard let element, let bundleID, let provider else { return submit() }
        let messaging = KeySynth.messagingBundles.contains(bundleID)
        let config = AssistConfig(fieldId: "field", task: .sentenceSuggest, timeoutMs: 30_000,
                                  debounceMs: messaging ? messagingIdleMs : typingDebounceMs, resendPolicy: .reRequestUnchanged,
                                  // shortcut: fixed daily caps, upgrade to a setting if people reach them.
                                  budget: AssistBudget(dailyRequestCap: 2_000, maxInputChars: 2_000, maxOutputTokens: 512, dailyTokenBudget: 2_000_000),
                                  completeOnIdle: messaging, technicalProfile: settings.isTechnical(element),
                                  englishVariant: settings.englishVariant)
        assist = AssistSession(provider: provider, listener: MainQueueAssistListener { [weak self] in self?.receiveAI($0) }, config: config)
        if let tone = toneInUse, let improveProvider = tonedProvider(tone.prompt) {
            var improveConfig = config
            improveConfig.fieldId = "improve"
            improve = AssistSession(provider: improveProvider,
                                    listener: MainQueueAssistListener { [weak self] in self?.receiveImprovement($0) }, config: improveConfig)
        }
        submit()
    }

    /// Switches the AI model; the current field starts over with a session on the new provider.
    /// `toned` builds the same model with a tone's prompt, for the blue layer.
    func useProvider(_ newProvider: AssistProvider?, toned: @escaping (String) -> AssistProvider?) {
        provider = newProvider
        tonedProvider = toned
        rerunCurrentFieldUncached()
    }

    /// Starts the current field over with nothing kept, for when the model or tone that produced the results changes.
    func rerunCurrentFieldUncached() {
        improvementSuggestions = []
        // Cached results came from the old model or tone, and a cache hit would show them without a re-run.
        resultCache.removeAll()
        resetCurrentField()
    }

    func resetCurrentField() {
        current = nil
        focusChanged()
    }

    private func selectionChanged() {
        guard let current, let element = tracker?.focusedElement, CFEqual(element, current.identity.element), let bundleID,
              case .success(let fresh) = reader.read(element, bundleID: bundleID) else { return }
        guard fresh.text == current.text else { return submit() }
        openCard(at: fresh.selection)
    }

    /// Reads a verified snapshot and submits it, unless the field is secure, not text, or an input method is composing.
    func submit() {
        guard !settings.paused, let element = tracker?.focusedElement, let bundleID,
              textRoles.contains(AX.string(element, kAXRoleAttribute) ?? ""),
              reader.refusal(for: element, bundleID: bundleID) == nil, !InputMethodPolicy.blocksWritesNow(),
              case .success(let fresh) = reader.read(element, bundleID: bundleID),
              // Only English prose is checked: an empty box, a pasted token or another language shows nothing.
              isLikelyEnglishProse(text: fresh.text) else {
            hideAll()
            indicator.hide()
            current = nil
            return
        }
        // Spurious value notifications must not re-run the model on unchanged text.
        if let current, CFEqual(current.identity.element, fresh.identity.element), current.text == fresh.text { return }
        card.hide()
        list.hide()
        cardSuggestion = nil
        // Suggestions in sentences the edit did not touch stay visible at their new offsets until fresh results arrive.
        if let previous = current, CFEqual(previous.identity.element, fresh.identity.element) {
            aiSuggestions = carried(aiSuggestions, from: previous.text, to: fresh.text)
            grammarSuggestions = carried(grammarSuggestions, from: previous.text, to: fresh.text)
            improvementSuggestions = carried(improvementSuggestions, from: previous.text, to: fresh.text)
            let changed = TextChangeShift.changedRange(from: previous.text, to: fresh.text)
            let units = Array(fresh.text.utf16)
            heldRange = SentenceFixMerger.sentenceRange(containing: changed.lowerBound, in: units).lowerBound
                ..< max(changed.upperBound, SentenceFixMerger.sentenceRange(containing: changed.upperBound, in: units).upperBound)
        } else if let cached = resultCache.first(where: { CFEqual($0.element, fresh.identity.element) && $0.text == fresh.text }) {
            // Same field, same text as when it was left: show what was on screen at once. Finished results need no
            // re-run; a check still running when the field was left (the AI after an Accept) is resumed below.
            aiSuggestions = cached.ai
            grammarSuggestions = cached.grammar
            improvementSuggestions = cached.improve
            heldRange = cached.held
            if cached.complete {
                current = fresh
                grammarReleasedRevision = fresh.revision
                redAnsweredRevision = fresh.revision
                analysed[fresh.revision] = fresh
                return redraw()
            }
        } else {
            aiSuggestions = []
            grammarSuggestions = []
            improvementSuggestions = []
            heldRange = nil
        }
        observeWatches(fresh.text, element: fresh.identity.element, byAssistant: replacing)
        current = fresh
        stampEditStart(revision: fresh.revision)
        redraw()
        analysed = analysed.filter { $0.key > fresh.revision - analysedSnapshotsKept }
        analysed[fresh.revision] = fresh
        try? grammar.submit(text: fresh.text, revision: UInt64(fresh.revision))
        try? assist?.submit(text: fresh.text, revision: UInt64(fresh.revision))
        try? improve?.submit(text: fresh.text, revision: UInt64(fresh.revision))
        guard assist != nil else {
            grammarReleasedRevision = fresh.revision
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + grammarWaitSeconds) { [weak self] in
            guard let self, self.current?.revision == fresh.revision else { return }
            self.grammarReleasedRevision = fresh.revision
            self.redraw()
        }
    }

    // MARK: - Results

    private func receiveGrammar(_ result: CheckResult) {
        guard let diagnostics = eligible(result) else { return }
        // A warning with no fix (for example "sentence too long") has nothing to accept, so it is not shown at all.
        // Several fixes in one sentence become one whole-sentence fix, so a single Accept finishes the sentence.
        let text = current?.text ?? ""
        let fixable = dictionary.withoutDictionaryWords(
            TokenLikeWordFilter.withoutTokens(NameSpellingFilter.withoutNameSpellings(diagnostics.filter { !$0.edits.isEmpty })))
        let misspellings = fixable.filter { $0.kind == "Spelling" }
        let merged = SentenceFixMerger.merge(sentenceCased(fixable), in: text)
        grammarSuggestions = merged.compactMap { settled($0, in: text) }.map { fix in
            let inside = Set(misspellings.filter { $0.utf16Start >= fix.utf16Start && $0.utf16End <= fix.utf16End }.map(\.original))
            var shown = ShownSuggestion(diagnostic: fix, isAI: false)
            shown.dictionaryWord = inside.count == 1 ? inside.first : nil
            return shown
        }.filter { !dismissed.contains($0.dismissKey) }
        redrawForFreshResult()
    }

    private func receiveAI(_ result: AssistResult) {
        let guarded = result.rejectedName + result.rejectedHedge + result.rejectedDialect + result.rejectedNeighbour
            + result.rejectedProtectedToken
        if let bundleID { counters.add(.guardRejected, bundleID: bundleID, count: Int(guarded)) }
        guard Int(result.revision) == current?.revision else { return }
        // Any answer, rewrite or not, releases this revision's grammar fixes.
        grammarReleasedRevision = Int(result.revision)
        redAnsweredRevision = Int(result.revision)
        if case .providerFailed(.CredentialUnavailable) = result.outcome, provider.map({ $0.providerId() != "apple-fm" }) == true { keyRejected = true }
        if case .completed = result.outcome,
           let diagnostics = eligible(CheckResult(revision: result.revision, diagnostics: result.diagnostics, rejectedSpans: 0, rejectedEdits: 0)) {
            aiSuggestions = settledRewrites(sentenceCased(dictionary.keepingDictionaryWords(TokenLikeWordFilter.withoutTokens(withoutAccepted(diagnostics)))), improve: false).map { ShownSuggestion(diagnostic: $0, isAI: true) }.filter { !dismissed.contains($0.dismissKey) }
        }
        redrawForFreshResult()
        recordLatency(result)
    }

    /// Gate and unresolved-range filter for a result on the current revision; nil when it may not be shown.
    func eligible(_ result: CheckResult) -> [Diagnostic]? {
        let revision = Int(result.revision)
        guard revision == current?.revision, let snapshot = analysed[revision], gate(snapshot) == nil else { return nil }
        let inline = resolver.inlineChildren(of: snapshot.identity.element, pid: snapshot.identity.pid)
        return TextRepresentationAdapter.filter(result, analysedText: snapshot.text,
                                                unresolvedFrom: UnresolvedTextPolicy.firstUnresolvedOffset(value: snapshot.text, children: inline)).diagnostics
    }

    func gate(_ snapshot: TextSnapshot) -> ResultGate.Rejection? {
        let element = tracker?.focusedElement
        var text: String?
        if let element, let bundleID, case .success(let fresh) = reader.read(element, bundleID: bundleID) { text = fresh.text }
        return ResultGate.check(resultRevision: snapshot.revision, analysedText: snapshot.text, host: ResultGate.HostState(
            targetFrontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier == snapshot.identity.pid,
            sameElement: element.map { CFEqual($0, snapshot.identity.element) } ?? false,
            currentRevision: current?.revision, currentText: text, inputMethodActive: InputMethodPolicy.blocksWritesNow()))
    }

    /// Recomputes every underline from the current snapshot; also called periodically so scrolling never leaves one behind.
    func redraw() {
        defer { updateIndicator() }
        placedSuggestions = []
        guard let current, !(grammarSuggestions.isEmpty && aiSuggestions.isEmpty && improvementSuggestions.isEmpty) else { return overlay.hide() }
        // One step per sentence: grammar waits for the AI, and a sentence the AI rewrites shows only the rewrite.
        // Misspellings are certain enough to show at once.
        let released = grammarReleasedRevision == current.revision
        let grammar = grammarSuggestions.filter { fix in
            released || SentenceFixMerger.isSpelling(fix.diagnostic) || heldRange.map { fix.range.location >= $0.upperBound || fix.range.location + fix.range.length <= $0.lowerBound } ?? false
        }.filter { fix in
            !aiSuggestions.contains { $0.range.location < fix.range.location + fix.range.length && fix.range.location < $0.range.location + $0.range.length }
        }
        // Blue waits until red has answered, and never shares a sentence with any red suggestion, held or not.
        let shownBlue = redAnsweredRevision == current.revision ? ImprovementFilter.visible(improvementSuggestions.map(\.diagnostic),
                                                              red: (aiSuggestions + grammarSuggestions).map(\.diagnostic), in: current.text) : []
        let blue = improvementSuggestions.filter { shownBlue.contains($0.diagnostic) }
        let visible = AX.visibleFrame(current.identity.element)
        func place(_ suggestions: [ShownSuggestion]) -> [(suggestion: ShownSuggestion, rects: [CGRect])] {
            suggestions.compactMap { suggestion in
                guard let rects = placedRects(suggestion.range, in: current) else { return nil }
                // A line scrolled half out of the box still counts; anything less is not underlined.
                let shown = visible.map { visible in
                    rects.compactMap { rect -> CGRect? in
                        let inside = rect.intersection(visible)
                        return inside.isNull || inside.height < rect.height / 2 ? nil : inside
                    }
                } ?? rects
                return shown.isEmpty ? nil : (suggestion: suggestion, rects: shown)
            }
        }
        let placedRed = place(aiSuggestions + grammar), placedBlue = place(blue)
        let placed = placedRed + placedBlue
        let gateRejection = gate(current)
        recordDraw(current, shown: aiSuggestions + grammar + blue, placed: placed, gate: gateRejection)
        guard !placed.flatMap(\.rects).isEmpty, gateRejection == nil else { return hideAll() }
        placedSuggestions = placed
        noteFirstRedPlaced(placed.contains { !$0.suggestion.isImprovement }, revision: current.revision)
        // The card sits above the text; underlines of the next line must not show through it.
        func uncovered(_ rects: [CGRect]) -> [CGRect] {
            card.isShowing ? rects.filter { !OverlayController.toCocoa($0).intersects(card.frame) } : rects
        }
        overlay.show(rects: uncovered(placedRed.flatMap(\.rects)), revision: current.revision, element: current.identity.element,
                     blueRects: uncovered(placedBlue.flatMap(\.rects)))
        countShownImprovements(placedBlue.map(\.suggestion))
        let cardRects = placed.first { $0.suggestion.diagnostic == cardSuggestion?.diagnostic }?.rects ?? []
        if card.isShowing, cardRects.dropFirst().reduce(cardRects.first ?? .null, { $0.union($1) }) != cardAnchor { card.hide() }
    }

    func placedRects(_ range: CFRange, in snapshot: TextSnapshot) -> [CGRect]? {
        for strategy in [StrategyID.boundsForRange, .childElement] {
            if case .rects(let rects) = resolver.resolve(strategy, range: range, snapshot: snapshot) { return rects }
        }
        return nil
    }

    func hideAll() {
        overlay.hide()
        card.hide()
        list.hide()
        cardSuggestion = nil
        placedSuggestions = []
    }

    private func verifiedRevision() -> Int? {
        guard let current, let element = tracker?.focusedElement, let bundleID,
              case .success(let fresh) = reader.read(element, bundleID: bundleID), fresh.text == current.text else { return nil }
        return current.revision
    }

    private func frontmostFocusedElement() -> AXUIElement? {
        guard let app, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              !InputMethodPolicy.blocksWritesNow() else { return nil }
        return tracker?.focusedElement
    }
}
