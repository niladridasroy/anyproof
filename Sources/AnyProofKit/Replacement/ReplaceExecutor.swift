import AppKit
import ApplicationServices

public enum ReplacePath: String, CaseIterable {
    case ax
    case paste
}

public enum ReplaceOutcome {
    case confirmed
    /// A precondition or clipboard check failed before anything was written.
    case aborted(String)
    /// The app refused part of the write path (for example setting the selection); nothing was pasted or set.
    case writeFailed(String)
    /// Something was written but the field is not exactly prefix + replacement + suffix. Lengths only.
    case unconfirmed(commonPrefix: Int, commonSuffix: Int, lengthDelta: Int)

    public var code: String {
        switch self {
        case .confirmed: return "confirmed"
        case .aborted(let code): return code
        case .writeFailed(let code): return code
        case .unconfirmed: return "replace_unconfirmed"
        }
    }
}

public enum ClipboardOutcome: String {
    case untouched
    case restoredIdentical = "restored_identical"
    case restoredDifferent = "restored_different"
    case userChangePreserved = "user_change_preserved"
}

public enum UndoOutcome: String {
    case restoresOriginal
    case partial
    case noEffect
    case corrupts
    case unreadable
}

/// Test points between the steps of one replacement: fault injection and clipboard racing hook in here.
public struct ReplaceHooks {
    public var afterClipboardWrite: () async -> Void = {}
    public var beforePaste: () async -> Void = {}
    public var afterPaste: () async -> Void = {}

    public init() {}
}

/// Writes one replacement through one path, with every precondition re-checked immediately before the write,
/// and confirms it by re-reading the field. The write is never retried and never falls back to the other path.
@MainActor
public struct ReplaceExecutor {
    public let preconditions: ReplacePreconditions
    public let keys: KeySynth
    public let pasteboard: NSPasteboard

    public init(preconditions: ReplacePreconditions, keys: KeySynth, pasteboard: NSPasteboard = .general) {
        self.preconditions = preconditions
        self.keys = keys
        self.pasteboard = pasteboard
    }

    public func replace(_ request: ReplaceRequest, path: ReplacePath, hooks: ReplaceHooks = ReplaceHooks()) async
        -> (ReplaceOutcome, ClipboardOutcome) {
        if let failure = preconditions.check(request) { return (.aborted(failure.rawValue), .untouched) }
        let element = request.snapshot.identity.element
        let (selection, failure) = await selectExpected(request)
        guard let selection else { return (.writeFailed(failure), .untouched) }
        switch path {
        case .ax:
            if let failure = preconditions.check(request) { return (.aborted(failure.rawValue), .untouched) }
            let error = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, request.replacement as CFString)
            guard error == .success else { return (.writeFailed("ax_set_text_\(error.rawValue)"), .untouched) }
            return (await confirm(request), .untouched)
        case .paste:
            return await paste(request, selection: selection, hooks: hooks)
        }
    }

    private func paste(_ request: ReplaceRequest, selection: CFRange, hooks: ReplaceHooks) async -> (ReplaceOutcome, ClipboardOutcome) {
        // An empty clipboard pastes nothing, so a removal deletes the verified selection instead.
        if request.replacement.isEmpty {
            // With nothing selected, Delete would remove the character before the cursor.
            guard request.range.length > 0 else { return (.writeFailed("empty_edit"), .untouched) }
            if let failure = preconditions.check(request)?.rawValue ?? selectionMismatch(request, selection: selection) { return (.aborted(failure), .untouched) }
            do { try await keys.key(51) } catch { return (.aborted("delete_key_refused"), .untouched) }
            return (await confirm(request), .untouched)
        }
        let saved = PasteboardGuard.capture(pasteboard)
        let ours = PasteboardGuard.writeReplacement(request.replacement, to: pasteboard)
        await hooks.afterClipboardWrite()
        if let failure = preconditions.check(request)?.rawValue ?? selectionMismatch(request, selection: selection) {
            return (.aborted(failure), restore(saved, ifStill: ours))
        }
        await hooks.beforePaste()
        // A user copy since our write wins: never paste over it and never restore over it.
        guard pasteboard.changeCount == ours else { return (.aborted("paste_clipboard_changed"), .userChangePreserved) }
        do {
            try await keys.key(9, flags: .maskCommand)
        } catch {
            return (.aborted("paste_key_refused"), restore(saved, ifStill: ours))
        }
        await hooks.afterPaste()
        let outcome = await confirm(request)
        return (outcome, restore(saved, ifStill: ours))
    }

    private func restore(_ saved: PasteboardContents, ifStill ours: Int) -> ClipboardOutcome {
        guard pasteboard.changeCount == ours else { return .userChangePreserved }
        PasteboardGuard.restore(saved, to: pasteboard)
        return PasteboardGuard.capture(pasteboard) == saved ? .restoredIdentical : .restoredDifferent
    }

    /// Selects the expected text and returns the selection range used, or the failure code.
    /// Selection offsets can drift from value offsets (Slack: +2 after an emoji; the Claude app: 1 after a paragraph
    /// break), so the selected text itself must match. When it does not, a spot a character or two either side is
    /// tried, and taken only if the text around it matches too, so a repeated word nearby is never picked instead.
    /// An empty selection may report no selected text at all; that matches an empty expected string.
    private func selectExpected(_ request: ReplaceRequest) async -> (selection: CFRange?, failure: String) {
        let element = request.snapshot.identity.element
        let value = request.snapshot.text as NSString
        for shift in Self.selectionShifts {
            if shift != 0 {
                guard let window = Self.contextWindow(around: request.range, shift: shift, valueLength: value.length),
                      await select(window.selection, in: element) == nil,
                      AX.string(element, kAXSelectedTextAttribute) == value.substring(with: window.value) else { continue }
            }
            let selection = CFRange(location: request.range.location + shift, length: request.range.length)
            if let failure = await select(selection, in: element) {
                if shift == 0 { return (nil, failure) }
                continue
            }
            if (AX.string(element, kAXSelectedTextAttribute) ?? "") == request.expected { return (selection, "") }
        }
        return (nil, "select_text_mismatch")
    }

    private static let selectionShifts = [0, -1, 1, -2, 2]
    private static let shiftContextLength = 3

    /// The expected range widened by a few characters each side, in the value and in the shifted selection; nil
    /// when the shift runs off the start of the field.
    nonisolated static func contextWindow(around range: CFRange, shift: Int, valueLength: Int) -> (selection: CFRange, value: NSRange)? {
        let before = min(shiftContextLength, range.location)
        let after = min(shiftContextLength, max(0, valueLength - range.location - range.length))
        let start = range.location - before
        guard start + shift >= 0 else { return nil }
        let length = before + range.length + after
        return (CFRange(location: start + shift, length: length), NSRange(location: start, length: length))
    }

    /// Chromium applies AX selection changes asynchronously, so the read-back is polled briefly.
    private func select(_ range: CFRange, in element: AXUIElement) async -> String? {
        let error = AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, AX.rangeValue(range))
        guard error == .success else { return "select_set_\(error.rawValue)" }
        for _ in 0..<20 {
            if let applied = AX.selectedRange(element), applied.location == range.location, applied.length == range.length { return nil }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return "select_not_applied"
    }

    private func selectionMismatch(_ request: ReplaceRequest, selection: CFRange) -> String? {
        let element = request.snapshot.identity.element
        guard let applied = AX.selectedRange(element),
              applied.location == selection.location, applied.length == selection.length,
              (AX.string(element, kAXSelectedTextAttribute) ?? "") == request.expected else { return "pre_selection_moved" }
        return nil
    }

    /// Polls the field for up to a second; anything other than the exact expected value is unconfirmed.
    private func confirm(_ request: ReplaceRequest) async -> ReplaceOutcome {
        let expected = Array(request.expectedResult.utf16)
        var observed: [UInt16] = []
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard case .success(let fresh) = preconditions.reader.read(request.snapshot.identity.element,
                                                                        bundleID: preconditions.bundleID) else { continue }
            observed = Array(fresh.text.utf16)
            if observed == expected { return .confirmed }
        }
        // An app that reports success but changes nothing has refused the write; only other states are unconfirmed.
        if observed == Array(request.snapshot.text.utf16) { return .writeFailed("write_no_effect") }
        return Self.unconfirmed(expected: expected, observed: observed)
    }

    public static func unconfirmed(expected: [UInt16], observed: [UInt16]) -> ReplaceOutcome {
        let prefix = zip(expected, observed).prefix { $0 == $1 }.count
        let suffix = zip(expected.reversed(), observed.reversed()).prefix { $0 == $1 }.count
        return .unconfirmed(commonPrefix: prefix, commonSuffix: suffix, lengthDelta: observed.count - expected.count)
    }

    /// One Cmd-Z after a confirmed replacement, classified against the original and the replaced text.
    /// Polls for up to 2 s so a slow undo is classified by where it settles; returns the outcome and settle time.
    public func undo(_ request: ReplaceRequest) async -> (UndoOutcome, Double) {
        do { try await keys.key(6, flags: .maskCommand) } catch { return (.unreadable, 0) }
        let start = Clock.now()
        var outcome = UndoOutcome.unreadable
        for _ in 0..<40 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard case .success(let fresh) = preconditions.reader.read(request.snapshot.identity.element,
                                                                        bundleID: preconditions.bundleID) else { continue }
            outcome = Self.classifyUndo(original: request.snapshot.text, replaced: request.expectedResult, observed: fresh.text,
                                        range: request.range)
            if outcome == .restoresOriginal { break }
        }
        let settled = Clock.ms(since: start)
        // A restore that does not hold is not a restore: re-read once the app has had time to finish.
        if outcome == .restoresOriginal {
            try? await Task.sleep(nanoseconds: 800_000_000)
            if case .success(let later) = preconditions.reader.read(request.snapshot.identity.element, bundleID: preconditions.bundleID),
               later.text != request.snapshot.text {
                outcome = Self.classifyUndo(original: request.snapshot.text, replaced: request.expectedResult,
                                            observed: later.text, range: request.range)
            }
        }
        return (outcome, settled)
    }

    public static func classifyUndo(original: String, replaced: String, observed: String, range: CFRange) -> UndoOutcome {
        if observed == original { return .restoresOriginal }
        if observed == replaced { return .noEffect }
        let originalUnits = Array(original.utf16), observedUnits = Array(observed.utf16)
        let prefix = Array(originalUnits[..<range.location])
        let suffix = Array(originalUnits[(range.location + range.length)...])
        let intact = observedUnits.starts(with: prefix) && observedUnits.reversed().starts(with: suffix.reversed())
            && observedUnits.count >= prefix.count + suffix.count
        return intact ? .partial : .corrupts
    }
}
