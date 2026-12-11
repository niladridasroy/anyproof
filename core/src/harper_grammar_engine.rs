use crate::diagnostic::{Diagnostic, TextEdit};
use crate::edit_validation::validate_range;
use crate::technical_profile::apply_technical_profile;
use crate::utf16_mapping::Utf16Mapping;
use harper_core::linting::{LintGroup, Linter, Suggestion};
use harper_core::spell::FstDictionary;
use harper_core::{Dialect, Document};

/// Diagnostics for one text snapshot. The engine knows nothing about host applications.
pub trait GrammarEngine {
    /// Returns diagnostics in UTF-16 ranges of `text`, how many lints were unmappable, and how many edits failed
    /// validation. Every returned range has passed `validate_range` against `text`.
    fn check(&mut self, text: &str) -> (Vec<Diagnostic>, u32, u32);
}

/// The only place that understands Harper's offsets (Unicode-scalar indices into the document source).
pub struct HarperGrammarEngine {
    linter: LintGroup,
    technical_profile: bool,
}

impl HarperGrammarEngine {
    pub fn new() -> Self {
        Self::with_dialect(Dialect::American)
    }

    pub fn with_dialect(dialect: Dialect) -> Self {
        Self { linter: LintGroup::new_curated(FstDictionary::curated(), dialect), technical_profile: false }
    }

    /// The opt-in Technical Writing profile (`technical_profile.rs`).
    pub fn technical() -> Self {
        Self { technical_profile: true, ..Self::new() }
    }
}

impl Default for HarperGrammarEngine {
    fn default() -> Self {
        Self::new()
    }
}

impl GrammarEngine for HarperGrammarEngine {
    fn check(&mut self, text: &str) -> (Vec<Diagnostic>, u32, u32) {
        let document = Document::new_plain_english_curated(text);
        let source: Vec<char> = text.chars().collect();
        let mapping = Utf16Mapping::new(text);
        let units: Vec<u16> = text.encode_utf16().collect();
        // Spans index Harper's own source; if that ever differs from the snapshot, no span can be trusted.
        if document.get_source() != source.as_slice() {
            let lints = self.linter.lint(&document);
            return (Vec::new(), lints.len() as u32, 0);
        }
        let mut diagnostics = Vec::new();
        let (mut rejected_spans, mut rejected_edits) = (0u32, 0u32);
        for lint in self.linter.lint(&document) {
            let (start, end) = (lint.span.start, lint.span.end);
            let Some((utf16_start, utf16_end)) = mapping.utf16_range(start, end) else {
                rejected_spans += 1;
                continue;
            };
            let original: String = source[start..end].iter().collect();
            if validate_range(&units, utf16_start, utf16_end, &original, None).is_err() {
                rejected_spans += 1;
                continue;
            }
            let mut edits = Vec::new();
            for suggestion in &lint.suggestions {
                let edit = match suggestion {
                    Suggestion::ReplaceWith(chars) => {
                        TextEdit { utf16_start, utf16_end, original: original.clone(), replacement: chars.iter().collect() }
                    }
                    Suggestion::InsertAfter(chars) => TextEdit {
                        utf16_start: utf16_end, utf16_end, original: String::new(), replacement: chars.iter().collect(),
                    },
                    Suggestion::Remove => TextEdit { utf16_start, utf16_end, original: original.clone(), replacement: String::new() },
                };
                match validate_range(&units, edit.utf16_start, edit.utf16_end, &edit.original, Some(&edit.replacement)) {
                    Ok(()) => edits.push(edit),
                    Err(_) => rejected_edits += 1,
                }
            }
            diagnostics.push(Diagnostic {
                utf16_start,
                utf16_end,
                original,
                kind: lint.lint_kind.to_string(),
                message: lint.message.clone(),
                edits,
                // shortcut: harper 3.2 lints carry no rule key; fill it from per-rule linting when "ignore rule" is built.
                rule_id: None,
            });
        }
        if self.technical_profile {
            diagnostics = apply_technical_profile(text, diagnostics).0;
        }
        (diagnostics, rejected_spans, rejected_edits)
    }
}

#[cfg(test)]
mod dialect_tests {
    use super::*;

    fn flagged(dialect: Dialect, text: &str) -> Vec<String> {
        let (diagnostics, _, _) = HarperGrammarEngine::with_dialect(dialect).check(text);
        diagnostics.into_iter().map(|diagnostic| diagnostic.original).collect()
    }

    #[test]
    fn british_spellings_are_flagged_only_under_american() {
        let text = "We organised the programme and liked the colour.";
        let american = flagged(Dialect::American, text);
        assert!(american.iter().any(|word| word == "colour"), "American flags: {american:?}");
        for dialect in [Dialect::British, Dialect::Indian, Dialect::Australian] {
            let found = flagged(dialect, text);
            assert!(!found.iter().any(|word| ["colour", "organised", "programme"].contains(&word.as_str())), "{dialect:?} flags: {found:?}");
        }
    }
}
