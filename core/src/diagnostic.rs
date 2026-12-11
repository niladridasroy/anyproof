/// One proposed edit against the immutable snapshot of its `CheckResult.revision`. `original` is the exact
/// text at the range in that snapshot, so the host can verify it before writing. Edits of one diagnostic are
/// alternatives: a host applies at most one, and any applied edit voids every diagnostic of that revision.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct TextEdit {
    pub utf16_start: u32,
    pub utf16_end: u32,
    pub original: String,
    pub replacement: String,
}

/// A finding against one exact snapshot. `original` is the text at the range.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct Diagnostic {
    pub utf16_start: u32,
    pub utf16_end: u32,
    pub original: String,
    pub kind: String,
    pub message: String,
    pub edits: Vec<TextEdit>,
    /// Stable engine-namespaced rule key (`harper.<rule>`); None for AI suggestions. Never a display label.
    #[uniffi(default = None)]
    pub rule_id: Option<String>,
}

/// Diagnostics tagged with the revision they were computed for.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct CheckResult {
    pub revision: u64,
    pub diagnostics: Vec<Diagnostic>,
    /// Harper lints whose span could not be mapped onto this snapshot; dropped, never guessed.
    pub rejected_spans: u32,
    /// Edits dropped by validation (range, boundary or expected-text mismatch, or an empty no-op).
    pub rejected_edits: u32,
}
