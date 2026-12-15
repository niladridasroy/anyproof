import Foundation

/// Timings and counts for one revision's suggestions, never text, so the owner can compare speed before and after a change.
public struct LatencyRecord: Equatable {
    public let revision: Int
    public let editToRedMs: Int?
    public let editToAIMs: Int?
    public let providerMs: Int
    public let sentencesSent: Int
    public let sentencesReused: Int

    public init(revision: Int, editToRedMs: Int?, editToAIMs: Int?, providerMs: Int, sentencesSent: Int, sentencesReused: Int) {
        self.revision = revision
        self.editToRedMs = editToRedMs
        self.editToAIMs = editToAIMs
        self.providerMs = providerMs
        self.sentencesSent = sentencesSent
        self.sentencesReused = sentencesReused
    }

    public var line: String {
        "rev=\(revision) edit_to_red_ms=\(editToRedMs ?? -1) edit_to_ai_ms=\(editToAIMs ?? -1) "
            + "provider_ms=\(providerMs) sent=\(sentencesSent) reused=\(sentencesReused)"
    }
}
