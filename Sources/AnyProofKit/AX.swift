import ApplicationServices
import Foundation

/// Thin, typed access to the HIServices accessibility API.
public enum AX {
    public static func value(_ element: AXUIElement, _ name: String) -> (CFTypeRef?, AXError) {
        var result: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, name as CFString, &result)
        return (result, error)
    }

    public static func string(_ element: AXUIElement, _ name: String) -> String? {
        value(element, name).0 as? String
    }

    public static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let raw = value(element, name).0, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    public static func elements(_ element: AXUIElement, _ name: String) -> [AXUIElement] {
        guard let raw = value(element, name).0 as? [AnyObject] else { return [] }
        return raw.compactMap { item in
            CFGetTypeID(item) == AXUIElementGetTypeID() ? (item as! AXUIElement) : nil
        }
    }

    public static func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = axValue(value(element, kAXPositionAttribute).0, .cgPoint, CGPoint.zero),
              let size = axValue(value(element, kAXSizeAttribute).0, .cgSize, CGSize.zero) else { return nil }
        return CGRect(origin: position, size: size)
    }

    public static func selectedRange(_ element: AXUIElement) -> CFRange? {
        axValue(value(element, kAXSelectedTextRangeAttribute).0, .cfRange, CFRange())
    }

    public static func parameterized(_ element: AXUIElement, _ name: String, _ argument: CFTypeRef) -> (CFTypeRef?, AXError) {
        var result: CFTypeRef?
        let error = AXUIElementCopyParameterizedAttributeValue(element, name as CFString, argument, &result)
        return (result, error)
    }

    public static func rangeValue(_ range: CFRange) -> AXValue {
        var copy = range
        return AXValueCreate(.cfRange, &copy)!
    }

    public static func rect(_ raw: CFTypeRef?) -> CGRect? {
        axValue(raw, .cgRect, CGRect.zero)
    }

    public static func setBool(_ element: AXUIElement, _ name: String, _ flag: Bool) -> AXError {
        AXUIElementSetAttributeValue(element, name as CFString, (flag ? kCFBooleanTrue : kCFBooleanFalse) as CFTypeRef)
    }

    public static func setSize(_ element: AXUIElement, _ size: CGSize) -> AXError {
        var copy = size
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &copy)!)
    }

    /// The part of an element actually on screen: a text view can be taller than the scroll area and window around it.
    /// A container that does not overlap the element at all is ignored: browsers can report such a scroll area.
    public static func visibleFrame(_ element: AXUIElement) -> CGRect? {
        guard var visible = frame(element), !visible.isEmpty else { return nil }
        for container in [ancestor(of: element, role: kAXScrollAreaRole), AX.element(element, kAXWindowAttribute)] {
            guard let container, let bounds = frame(container) else { continue }
            let inside = visible.intersection(bounds)
            if !inside.isNull, !inside.isEmpty { visible = inside }
        }
        return visible
    }

    public static func ancestor(of element: AXUIElement, role wanted: String, maxDepth: Int = 30) -> AXUIElement? {
        var current: AXUIElement? = element
        for _ in 0..<maxDepth {
            guard let node = current else { return nil }
            if string(node, kAXRoleAttribute) == wanted { return node }
            current = AX.element(node, kAXParentAttribute)
        }
        return nil
    }

    private static func axValue<T>(_ raw: CFTypeRef?, _ type: AXValueType, _ initial: T) -> T? {
        guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var result = initial
        return AXValueGetValue(raw as! AXValue, type, &result) ? result : nil
    }
}
