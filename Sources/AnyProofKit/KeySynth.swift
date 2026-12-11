import AppKit
import CoreGraphics

public enum KeySynthError: Error {
    case blockedInMessagingApp(String)
    case targetNotFrontmost
}

/// Synthesises the keystrokes of a replacement. In messaging apps it can never submit: no Return/Enter, no line breaks.
public struct KeySynth {
    public static let messagingBundles: Set<String> = [
        "com.tinyspeck.slackmacgap", "net.whatsapp.WhatsApp", "com.anthropic.claudefordesktop",
    ]
    /// Return, keypad Enter and the old PowerBook Enter key.
    public static let submitKeyCodes: Set<CGKeyCode> = [36, 52, 76]
    /// Control characters (including U+0003 Enter, U+0085 next line) and the Unicode line/paragraph separators.
    private static let submitCharacters = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "\u{2028}\u{2029}"))

    public let targetBundleID: String
    /// System-level delivery for apps that drop pid-targeted events (WhatsApp's child-window composer).
    public var deliversThroughSystem = false
    /// The exact process under test; without it the first running instance of the bundle is used, which is
    /// ambiguous while a relaunched app's old instance is still shutting down.
    public var targetPID: pid_t?
    /// Re-checked before every chunk or key: for example, that the exact element under test still has focus.
    public var focusGuard: () -> Bool = { true }

    public init(targetBundleID: String) { self.targetBundleID = targetBundleID }

    private var isMessaging: Bool { Self.messagingBundles.contains(targetBundleID) }

    public func checkText(_ text: String) throws {
        if isMessaging, text.unicodeScalars.contains(where: { Self.submitCharacters.contains($0) }) {
            throw KeySynthError.blockedInMessagingApp("control_character")
        }
    }

    /// Control-M and Control-J act as Return in many text fields, so no Control chord is sent to a messaging app.
    public func checkKey(_ code: CGKeyCode, flags: CGEventFlags = []) throws {
        if isMessaging, Self.submitKeyCodes.contains(code) { throw KeySynthError.blockedInMessagingApp("submit_key") }
        if isMessaging, flags.contains(.maskControl) { throw KeySynthError.blockedInMessagingApp("control_chord") }
    }

    public func type(_ text: String) async throws {
        try checkText(text)
        var chunk = ""
        for character in text {
            if chunk.utf16.count + character.utf16.count > 16 {
                try post(chunk)
                chunk = ""
                try await Task.sleep(nanoseconds: 15_000_000)
            }
            chunk.append(character)
        }
        if !chunk.isEmpty { try post(chunk) }
    }

    public func key(_ code: CGKeyCode, flags: CGEventFlags = [], repeat count: Int = 1) async throws {
        try checkKey(code, flags: flags)
        for _ in 0..<count {
            try requireFrontmost()
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
                event?.flags = flags
                try deliver(event)
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    public func scroll(lines: Int32, at point: CGPoint) {
        CGWarpMouseCursorPosition(point)
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0)
        event?.location = point
        event?.post(tap: .cghidEventTap)
    }

    private func post(_ chunk: String) throws {
        try requireFrontmost()
        let units = Array(chunk.utf16)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
            event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            try deliver(event)
        }
    }

    private func deliver(_ event: CGEvent?) throws {
        if deliversThroughSystem {
            try requireFrontmost()
            event?.post(tap: .cghidEventTap)
        } else {
            event?.postToPid(try targetPid())
        }
    }

    /// Keystrokes are delivered to the target process only, so a focus change between check and post cannot leak them elsewhere.
    private func targetPid() throws -> pid_t {
        if let targetPID { return targetPID }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: targetBundleID).first else {
            throw KeySynthError.targetNotFrontmost
        }
        return app.processIdentifier
    }

    private func requireFrontmost() throws {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == targetBundleID,
              targetPID.map({ NSWorkspace.shared.frontmostApplication?.processIdentifier == $0 }) ?? true else {
            throw KeySynthError.targetNotFrontmost
        }
        guard focusGuard() else { throw KeySynthError.targetNotFrontmost }
    }
}
