import Foundation

/// Numbers-only debugging files for diagnosing the app on a developer's Mac. They are written only when the
/// `diagnosticTraces` default is on, so a downloaded copy writes none of them.
public struct DiagnosticFiles {
    public enum File: String, CaseIterable {
        case indicatorTrace = "indicator-trace.txt"
        case lastDraw = "last-draw.txt"
        case lastAcceptFailure = "last-accept-failure.txt"
        case latencyTrace = "latency-trace.txt"
    }

    public let folder: URL
    public let enabled: Bool

    public init(folder: URL, enabled: Bool) {
        self.folder = folder
        self.enabled = enabled
    }

    public func url(_ file: File) -> URL { folder.appendingPathComponent(file.rawValue) }

    public func write(_ contents: String, to file: File) {
        guard enabled else { return }
        try? contents.write(to: url(file), atomically: true, encoding: .utf8)
    }

    /// Earlier versions wrote these files for everyone; they are removed when the switch is off.
    public func removeAll() {
        for file in File.allCases { try? FileManager.default.removeItem(at: url(file)) }
    }
}
