//! Opt-in Technical Writing profile: drops diagnostics inside backtick code spans and spelling diagnostics
//! on identifier-shaped tokens. It never infers code where the host gave no backticks, and leaves grammar
//! and punctuation diagnostics alone.

use crate::diagnostic::Diagnostic;

const SPELLING_KIND: &str = "Spelling";
const IDENTIFIER_MARKS: [char; 5] = ['_', '.', ':', '/', '#'];

#[derive(Debug, Default, PartialEq, Eq)]
pub struct TechnicalSuppression {
    pub in_code_span: u32,
    pub identifier_spelling: u32,
}

/// UTF-16 ranges between matching single backticks on the same line; an unmatched backtick opens nothing.
fn code_spans(text: &str) -> Vec<(u32, u32)> {
    let mut spans = Vec::new();
    let mut open: Option<u32> = None;
    let mut offset = 0u32;
    for character in text.chars() {
        match (character, open) {
            ('`', None) => open = Some(offset),
            ('`', Some(start)) => {
                spans.push((start, offset + 1));
                open = None;
            }
            ('\n', _) => open = None,
            _ => {}
        }
        offset += character.len_utf16() as u32;
    }
    spans
}

/// `snake_case`, `camelCase`, `HTTP2`, `serde::de`, `config.yaml`: code-like, not misspelled prose.
pub(crate) fn is_identifier_shaped(token: &str) -> bool {
    let has_inner_capital = token.chars().skip(1).any(char::is_uppercase) && token.chars().any(char::is_lowercase);
    let has_digit = token.chars().any(|character| character.is_ascii_digit());
    has_inner_capital || has_digit || token.contains(IDENTIFIER_MARKS)
}

pub fn apply_technical_profile(text: &str, diagnostics: Vec<Diagnostic>) -> (Vec<Diagnostic>, TechnicalSuppression) {
    let spans = code_spans(text);
    let mut suppression = TechnicalSuppression::default();
    let kept = diagnostics
        .into_iter()
        .filter(|diagnostic| {
            if spans.iter().any(|(start, end)| diagnostic.utf16_start >= *start && diagnostic.utf16_start < *end) {
                suppression.in_code_span += 1;
                return false;
            }
            if diagnostic.kind == SPELLING_KIND && is_identifier_shaped(&diagnostic.original) {
                suppression.identifier_spelling += 1;
                return false;
            }
            true
        })
        .collect();
    (kept, suppression)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn diagnostic(text: &str, word: &str, kind: &str) -> Diagnostic {
        let byte = text.find(word).unwrap();
        let start = text[..byte].encode_utf16().count() as u32;
        Diagnostic {
            utf16_start: start,
            utf16_end: start + word.encode_utf16().count() as u32,
            original: word.into(),
            kind: kind.into(),
            message: String::new(),
            edits: Vec::new(),
            rule_id: None,
        }
    }

    #[test]
    fn code_spans_and_identifier_spellings_are_dropped_only_in_the_profile_cases() {
        let text = "Call `fooBar` then set max_retries, but teh docs say otherwise.";
        let (kept, suppression) = apply_technical_profile(text, vec![
            diagnostic(text, "fooBar", "Spelling"),
            diagnostic(text, "max_retries", "Spelling"),
            diagnostic(text, "teh", "Spelling"),
            diagnostic(text, "max_retries", "Punctuation"),
        ]);
        assert_eq!(suppression, TechnicalSuppression { in_code_span: 1, identifier_spelling: 1 });
        assert_eq!(kept.iter().map(|diagnostic| (diagnostic.original.as_str(), diagnostic.kind.as_str())).collect::<Vec<_>>(),
                   vec![("teh", "Spelling"), ("max_retries", "Punctuation")]);
    }

    #[test]
    fn without_backticks_nothing_is_treated_as_code() {
        let text = "Call fooBaz and recieve the result.";
        let (kept, suppression) = apply_technical_profile(text, vec![diagnostic(text, "recieve", "Spelling")]);
        assert_eq!(kept.len(), 1);
        assert_eq!(suppression, TechnicalSuppression::default());
    }

    #[test]
    fn an_unmatched_backtick_opens_no_span() {
        let text = "It's a `typo here\nand teh rest.";
        let (kept, _) = apply_technical_profile(text, vec![diagnostic(text, "teh", "Spelling")]);
        assert_eq!(kept.len(), 1);
    }
}
