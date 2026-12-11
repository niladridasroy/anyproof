import ApplicationServices
import Foundation

public enum FocusEventKind: String {
    case appActivated = "app_activated"
    case focusChanged = "focus_changed"
    case valueChanged = "value_changed"
    case selectionChanged = "selection_changed"
}

public struct FocusEvent {
    public let kind: FocusEventKind
    public let element: AXUIElement
    public let receivedAt: UInt64
}

/// Tracking of one application's focused element via AXObserver, plus `refocusIfChanged` for the host's timer:
/// Chromium apps build their accessibility tree after we attach, and some replace the text box without a focus
/// notification, so an event-only tracker can stay attached to the wrong element.
public final class FocusTracker {
    public let pid: pid_t
    public let appElement: AXUIElement
    public var onEvent: ((FocusEvent) -> Void)?
    public private(set) var counts: [FocusEventKind: Int] = [:]
    public private(set) var registrationErrors: [String: AXError] = [:]

    private var observer: AXObserver?
    private var watchedElement: AXUIElement?

    public init(pid: pid_t) {
        self.pid = pid
        self.appElement = AXUIElementCreateApplication(pid)
    }

    deinit { stop() }

    public func start() -> AXError {
        AXUIElementSetMessagingTimeout(appElement, 1.0)
        var created: AXObserver?
        let error = AXObserverCreate(pid, { _, element, name, refcon in
            guard let refcon else { return }
            Unmanaged<FocusTracker>.fromOpaque(refcon).takeUnretainedValue().handle(element: element, name: name as String)
        }, &created)
        guard error == .success, let created else { return error }
        observer = created
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
        for name in [kAXFocusedUIElementChangedNotification, kAXApplicationActivatedNotification] {
            registrationErrors[name] = AXObserverAddNotification(created, appElement, name as CFString, refcon)
        }
        if let focused = AX.element(appElement, kAXFocusedUIElementAttribute) { watch(focused) }
        return .success
    }

    public func stop() {
        guard let observer else { return }
        unwatch()
        AXObserverRemoveNotification(observer, appElement, kAXFocusedUIElementChangedNotification as CFString)
        AXObserverRemoveNotification(observer, appElement, kAXApplicationActivatedNotification as CFString)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        self.observer = nil
    }

    public var focusedElement: AXUIElement? { AX.element(appElement, kAXFocusedUIElementAttribute) }

    /// Re-reads the focused element; when it is not the one being watched, watches it and reports a focus change.
    @discardableResult
    public func refocusIfChanged() -> Bool {
        guard observer != nil else { return false }
        let focused = focusedElement
        guard !Self.sameElement(focused, watchedElement) else { return false }
        if let focused { watch(focused) } else { unwatch() }
        counts[.focusChanged, default: 0] += 1
        onEvent?(FocusEvent(kind: .focusChanged, element: focused ?? appElement, receivedAt: Clock.now()))
        return true
    }

    static func sameElement(_ first: AXUIElement?, _ second: AXUIElement?) -> Bool {
        switch (first, second) {
        case (nil, nil): return true
        case let (first?, second?): return CFEqual(first, second)
        default: return false
        }
    }

    private var refcon: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    private func watch(_ element: AXUIElement) {
        guard let observer else { return }
        unwatch()
        watchedElement = element
        for name in [kAXValueChangedNotification, kAXSelectedTextChangedNotification] {
            registrationErrors[name] = AXObserverAddNotification(observer, element, name as CFString, refcon)
        }
    }

    private func unwatch() {
        guard let observer, let element = watchedElement else { return }
        for name in [kAXValueChangedNotification, kAXSelectedTextChangedNotification] {
            AXObserverRemoveNotification(observer, element, name as CFString)
        }
        watchedElement = nil
    }

    private func handle(element: AXUIElement, name: String) {
        let kind: FocusEventKind
        switch name {
        case kAXFocusedUIElementChangedNotification:
            kind = .focusChanged
            watch(element)
        case kAXApplicationActivatedNotification:
            kind = .appActivated
            if let focused = focusedElement { watch(focused) }
        case kAXValueChangedNotification: kind = .valueChanged
        case kAXSelectedTextChangedNotification: kind = .selectionChanged
        default: return
        }
        counts[kind, default: 0] += 1
        onEvent?(FocusEvent(kind: kind, element: element, receivedAt: Clock.now()))
    }
}

public enum Clock {
    public static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
    public static func ms(since start: UInt64) -> Double { Double(now() &- start) / 1_000_000 }
}
