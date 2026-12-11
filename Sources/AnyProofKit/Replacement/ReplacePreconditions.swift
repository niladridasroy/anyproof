import AppKit
import ApplicationServices

/// One replacement: swap `expected` at `range` (UTF-16, in `snapshot.text`) for `replacement`.
public struct ReplaceRequest {
    public let snapshot: TextSnapshot
    public let range: CFRange
    public let expected: String
    public let replacement: String

    public init(snapshot: TextSnapshot, range: CFRange, expected: String, replacement: String) {
        self.snapshot = snapshot
        self.range = range
        self.expected = expected
        self.replacement = replacement
    }

    /// The field's exact expected value after a successful write.
    public var expectedResult: String {
        (snapshot.text as NSString).replacingCharacters(in: NSRange(location: range.location, length: range.length), with: replacement)
    }
}

public enum PreconditionFailure: String {
    case notFrontmost = "pre_not_frontmost"
    case secure = "pre_secure"
    case elementChanged = "pre_element_changed"
    case imeActive = "pre_ime_active"
    case targetMismatch = "pre_target_mismatch"
    case revisionChanged = "pre_revision_changed"
}

/// The six write preconditions. Order matters only for which code a fault reports: the secure check runs on
/// whatever is focused now, and the target check runs before the whole-value check so an edit inside the
/// target word is reported as a target mismatch rather than a generic revision change.
public struct ReplacePreconditions {
    public let reader: SnapshotReader
    public let bundleID: String
    public let imeBlocksWrites: () -> Bool

    public init(reader: SnapshotReader, bundleID: String, imeBlocksWrites: @escaping () -> Bool = InputMethodPolicy.blocksWritesNow) {
        self.reader = reader
        self.bundleID = bundleID
        self.imeBlocksWrites = imeBlocksWrites
    }

    public func check(_ request: ReplaceRequest) -> PreconditionFailure? {
        let identity = request.snapshot.identity
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == identity.pid else { return .notFrontmost }
        guard let focused = AX.element(AXUIElementCreateApplication(identity.pid), kAXFocusedUIElementAttribute) else {
            return .elementChanged
        }
        if reader.refusal(for: focused, bundleID: bundleID) != nil { return .secure }
        let now = ElementIdentity.of(focused)
        guard now.sameElement(as: identity), now.frame == identity.frame else { return .elementChanged }
        if imeBlocksWrites() { return .imeActive }
        guard case .success(let fresh) = reader.read(focused, bundleID: bundleID) else { return .elementChanged }
        let text = fresh.text as NSString
        guard request.range.location + request.range.length <= text.length,
              text.substring(with: NSRange(location: request.range.location, length: request.range.length)) == request.expected else {
            return .targetMismatch
        }
        guard fresh.text == request.snapshot.text else { return .revisionChanged }
        return nil
    }
}
