import ApplicationServices
import Foundation

public enum StrategyID: String, CaseIterable {
    case boundsForRange = "a_bounds_for_range"
    case textMarker = "b_text_marker"
    case childElement = "c_child_element"
}

public enum StrategyOutcome {
    case rects([CGRect])
    case unsupported(String)
}

/// Every strategy is read-only: none of them sets the selection or any other attribute.
public struct GeometryResolver {
    public let reader: SnapshotReader

    public init(reader: SnapshotReader) { self.reader = reader }

    public func resolve(_ strategy: StrategyID, range: CFRange, snapshot: TextSnapshot) -> StrategyOutcome {
        let element = snapshot.identity.element
        let outcome: StrategyOutcome
        switch strategy {
        case .boundsForRange: outcome = LineFragments.split(range) { boundsForRange(element, $0) }
        case .textMarker: outcome = LineFragments.split(range) { markerBounds(element, $0) }
        case .childElement: outcome = childBounds(snapshot: snapshot, range: range)
        }
        // A word's line fragment can never be wider than its own text field; such rects are container bounds.
        if case .rects(let rects) = outcome, let fieldWidth = AX.frame(element)?.width,
           rects.contains(where: { $0.width > fieldWidth + 4 }) {
            return .unsupported("rect_wider_than_field")
        }
        return outcome
    }

    private func boundsForRange(_ element: AXUIElement, _ range: CFRange) -> Result<CGRect, StrategyError> {
        let (raw, error) = AX.parameterized(element, kAXBoundsForRangeParameterizedAttribute, AX.rangeValue(range))
        guard error == .success, let rect = AX.rect(raw) else { return .failure(StrategyError("ax_error_\(error.rawValue)")) }
        return .success(rect)
    }

    private func markerBounds(_ element: AXUIElement, _ range: CFRange) -> Result<CGRect, StrategyError> {
        let (start, startError) = AX.parameterized(element, "AXTextMarkerForIndex", range.location as CFNumber)
        let (end, endError) = AX.parameterized(element, "AXTextMarkerForIndex", (range.location + range.length) as CFNumber)
        guard let start, let end else { return .failure(StrategyError("marker_index_\(startError.rawValue)_\(endError.rawValue)")) }
        let (markerRange, rangeError) = AX.parameterized(element, "AXTextMarkerRangeForUnorderedTextMarkers", [start, end] as CFArray)
        guard let markerRange else { return .failure(StrategyError("marker_range_\(rangeError.rawValue)")) }
        let (raw, boundsError) = AX.parameterized(element, "AXBoundsForTextMarkerRange", markerRange)
        guard let rect = AX.rect(raw) else { return .failure(StrategyError("marker_bounds_\(boundsError.rawValue)")) }
        return .success(rect)
    }

    /// Maps the range onto descendant static-text elements, then asks each child for its own range bounds.
    private func childBounds(snapshot: TextSnapshot, range: CFRange) -> StrategyOutcome {
        let pid = snapshot.identity.pid
        let full = snapshot.text as NSString
        var cursor = 0
        var rects: [CGRect] = []
        var covered = 0
        for child in staticTextDescendants(of: snapshot.identity.element) {
            guard let text = reader.childText(child, pid: pid), !text.isEmpty else { continue }
            let found = full.range(of: text, options: [], range: NSRange(location: cursor, length: full.length - cursor))
            guard found.location != NSNotFound else { continue }
            cursor = found.location + found.length
            let overlapStart = max(found.location, range.location)
            let overlapEnd = min(found.location + found.length, range.location + range.length)
            guard overlapEnd > overlapStart else { continue }
            let local = CFRange(location: overlapStart - found.location, length: overlapEnd - overlapStart)
            switch LineFragments.split(local, { boundsForRange(child, $0) }) {
            case .rects(let childRects):
                rects += childRects
            case .unsupported:
                guard local.location == 0, local.length == found.length, let frame = AX.frame(child) else {
                    return .unsupported("child_partial_unsupported")
                }
                rects.append(frame)
            }
            covered += overlapEnd - overlapStart
        }
        guard covered == range.length, !rects.isEmpty else { return .unsupported("child_mapping_incomplete") }
        return .rects(LineFragments.mergeByLine(rects))
    }

    /// Inline children in document order: AXStaticText runs (read under the reader policy) and AXImage elements.
    public func inlineChildren(of element: AXUIElement, pid: pid_t, depth: Int = 0) -> [UnresolvedTextPolicy.InlineChild] {
        guard depth < 8 else { return [] }
        var found: [UnresolvedTextPolicy.InlineChild] = []
        for child in AX.elements(element, kAXChildrenAttribute) {
            switch AX.string(child, kAXRoleAttribute) {
            case kAXStaticTextRole: found.append(.text(reader.childText(child, pid: pid) ?? ""))
            case kAXImageRole: found.append(.nonText)
            default: found += inlineChildren(of: child, pid: pid, depth: depth + 1)
            }
        }
        return found
    }

    private func staticTextDescendants(of element: AXUIElement, depth: Int = 0) -> [AXUIElement] {
        guard depth < 8 else { return [] }
        var found: [AXUIElement] = []
        for child in AX.elements(element, kAXChildrenAttribute) {
            if AX.string(child, kAXRoleAttribute) == kAXStaticTextRole {
                found.append(child)
            } else {
                found += staticTextDescendants(of: child, depth: depth + 1)
            }
        }
        return found
    }
}

public struct StrategyError: Error {
    public let code: String
    public init(_ code: String) { self.code = code }
}

/// Turns a range into one rect per visual line, because a single bounds call returns the union across lines.
public enum LineFragments {
    public static func split(_ range: CFRange, _ bounds: (CFRange) -> Result<CGRect, StrategyError>) -> StrategyOutcome {
        guard range.length > 0 else { return .unsupported("empty_range") }
        let whole: CGRect
        let first: CGRect
        switch (bounds(range), bounds(CFRange(location: range.location, length: 1))) {
        case (.success(let w), .success(let f)): (whole, first) = (w, f)
        case (.failure(let e), _), (_, .failure(let e)): return .unsupported(e.code)
        }
        guard plausible(whole), plausible(first) else { return .unsupported("implausible_rect") }
        if whole.height <= first.height * 1.5 { return .rects([whole]) }
        var perCharacter: [CGRect] = []
        for offset in 0..<range.length {
            if case .success(let rect) = bounds(CFRange(location: range.location + offset, length: 1)), rect.width > 0 {
                perCharacter.append(rect)
            }
        }
        return perCharacter.isEmpty ? .unsupported("no_character_rects") : .rects(mergeByLine(perCharacter))
    }

    public static func mergeByLine(_ rects: [CGRect]) -> [CGRect] {
        var lines: [CGRect] = []
        for rect in rects.sorted(by: { ($0.midY, $0.minX) < ($1.midY, $1.minX) }) {
            if let last = lines.last, abs(last.midY - rect.midY) < min(last.height, rect.height) / 2 {
                lines[lines.count - 1] = last.union(rect)
            } else {
                lines.append(rect)
            }
        }
        return lines
    }

    public static func plausible(_ rect: CGRect) -> Bool {
        rect.width >= 0 && rect.height >= 4 && rect.height <= 2000 && rect.minX > -20000 && rect.minY > -20000
    }
}
