import Foundation

/// The host's final check on a delivered result, run on the main thread before anything is drawn or written.
/// The core only guarantees the result was newest when its delivery was decided; this check is part of the
/// correctness contract, not a second opinion. Content is compared directly because an app can change its value
/// without sending a notification (Chrome, after an AX caret move plus typing).
public enum ResultGate {
    public enum Rejection: String {
        case notFrontmost = "gate_not_frontmost"
        case elementChanged = "gate_element_changed"
        case staleRevision = "gate_stale_revision"
        case contentChanged = "gate_content_changed"
        case inputMethodActive = "gate_ime_active"
    }

    public struct HostState {
        public let targetFrontmost: Bool
        public let sameElement: Bool
        public let currentRevision: Int?
        public let currentText: String?
        public let inputMethodActive: Bool

        public init(targetFrontmost: Bool, sameElement: Bool, currentRevision: Int?, currentText: String?, inputMethodActive: Bool) {
            self.targetFrontmost = targetFrontmost
            self.sameElement = sameElement
            self.currentRevision = currentRevision
            self.currentText = currentText
            self.inputMethodActive = inputMethodActive
        }
    }

    /// Nil when the result for `resultRevision`, computed on `analysedText`, may be shown or acted on now.
    public static func check(resultRevision: Int, analysedText: String, host: HostState) -> Rejection? {
        guard host.targetFrontmost else { return .notFrontmost }
        guard host.sameElement else { return .elementChanged }
        guard !host.inputMethodActive else { return .inputMethodActive }
        guard host.currentText == analysedText else { return .contentChanged }
        guard host.currentRevision == resultRevision else { return .staleRevision }
        return nil
    }
}
