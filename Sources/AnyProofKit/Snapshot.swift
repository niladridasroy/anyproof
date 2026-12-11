import ApplicationServices
import Carbon
import Foundation

/// Identifies one focused text element; two snapshots of different elements never compare equal.
public struct ElementIdentity {
    public let element: AXUIElement
    public let pid: pid_t
    public let role: String
    public let frame: CGRect

    public static func of(_ element: AXUIElement) -> ElementIdentity {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return ElementIdentity(
            element: element,
            pid: pid,
            role: AX.string(element, kAXRoleAttribute) ?? "",
            frame: AX.frame(element) ?? .zero
        )
    }

    public func sameElement(as other: ElementIdentity) -> Bool {
        CFEqual(element, other.element) && pid == other.pid && role == other.role
    }
}

/// Text held in memory only; never written to logs, results or disk.
public struct TextSnapshot {
    public let identity: ElementIdentity
    public let revision: Int
    public let text: String
    public let selection: CFRange?
    public let contentHash: Int

    public var utf16Length: Int { text.utf16.count }
}

public enum ReadRefusal: String {
    case deniedApp = "denied_app"
    case secureField = "secure_field"
    case secureInput = "secure_input"
    case noValue = "no_value"
    case terminal = "terminal"
}

/// The only path to an element's text: applies the secure-field rules and counts every read.
public final class SnapshotReader {
    public static let deniedBundles: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm",
    ]
    /// Whole vendors whose apps are IDEs: their editors are code and their panels include terminals.
    public static let deniedBundlePrefixes: [String] = ["com.jetbrains."]
    private static let terminalSearchDepth = 4

    public private(set) var valueReadsByPid: [pid_t: Int] = [:]
    private var revisionCounter = 0

    public init() {}

    public func refusal(for element: AXUIElement, bundleID: String?) -> ReadRefusal? {
        if let bundleID, Self.deniedBundles.contains(bundleID) || Self.deniedBundlePrefixes.contains(where: bundleID.hasPrefix) {
            return .deniedApp
        }
        if IsSecureEventInputEnabled() { return .secureInput }
        let subrole = AX.string(element, kAXSubroleAttribute)
        let role = AX.string(element, kAXRoleAttribute)
        if subrole == kAXSecureTextFieldSubrole || role == "AXSecureTextField" { return .secureField }
        if Self.isInsideTerminal(element) { return .terminal }
        return nil
    }

    /// Terminals embedded in other apps (IDE panels, web terminals such as xterm.js) label themselves "Terminal…".
    static func isInsideTerminal(_ element: AXUIElement) -> Bool {
        var node: AXUIElement? = element
        for _ in 0..<terminalSearchDepth {
            // Window titles are document names, so a file called "terminal notes" must not count.
            guard let current = node, AX.string(current, kAXRoleAttribute) != kAXWindowRole else { return false }
            if [kAXDescriptionAttribute, kAXRoleDescriptionAttribute].contains(where: { isTerminalLabel(AX.string(current, $0)) }) {
                return true
            }
            node = AX.element(current, kAXParentAttribute)
        }
        return false
    }

    static func isTerminalLabel(_ label: String?) -> Bool {
        label?.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("terminal") ?? false
    }

    public func read(_ element: AXUIElement, bundleID: String?) -> Result<TextSnapshot, ReadRefusalError> {
        if let reason = refusal(for: element, bundleID: bundleID) { return .failure(ReadRefusalError(reason: reason)) }
        let identity = ElementIdentity.of(element)
        valueReadsByPid[identity.pid, default: 0] += 1
        guard let text = AX.string(element, kAXValueAttribute) else { return .failure(ReadRefusalError(reason: .noValue)) }
        revisionCounter += 1
        return .success(TextSnapshot(
            identity: identity,
            revision: revisionCounter,
            text: text,
            selection: AX.selectedRange(element),
            contentHash: text.hashValue
        ))
    }

    /// Reads a child element's text for geometry mapping under the same policy and counter.
    public func childText(_ element: AXUIElement, pid: pid_t) -> String? {
        valueReadsByPid[pid, default: 0] += 1
        return AX.string(element, kAXValueAttribute)
    }
}

public struct ReadRefusalError: Error {
    public let reason: ReadRefusal
}
