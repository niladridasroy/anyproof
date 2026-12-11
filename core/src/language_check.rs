//! Whether a field's text reads as English prose, so tokens, code and other languages are never checked.

use harper_core::spell::{Dictionary, FstDictionary};
use harper_core::{Document, TokenKind};

/// Share of lowercase words that must be dictionary words for the text to count as English.
const MIN_KNOWN_SHARE: f64 = 0.6;

#[uniffi::export]
pub fn is_likely_english_prose(text: String) -> bool {
    let document = Document::new_plain_english_curated(&text);
    let dictionary = FstDictionary::curated();
    let source = document.get_source();
    let (mut words, mut known) = (0u32, 0u32);
    for token in document.get_tokens() {
        if !matches!(token.kind, TokenKind::Word(_)) {
            continue;
        }
        let chars = token.get_ch(source);
        // A capitalised word counts only when it is a dictionary word ("Hello", "The", "I"), so a text typed from
        // scratch is checked from its first word; unknown ones are mostly names, which are in no dictionary.
        if chars.first().is_some_and(|first| first.is_uppercase()) {
            let lowered: Vec<char> = chars.iter().flat_map(|letter| letter.to_lowercase()).collect();
            if dictionary.contains_word(chars) || dictionary.contains_word(&lowered) {
                words += 1;
                known += 1;
            }
            continue;
        }
        words += 1;
        if dictionary.contains_word(chars) {
            known += 1;
        }
    }
    words > 0 && f64::from(known) / f64::from(words) >= MIN_KNOWN_SHARE
}

#[cfg(test)]
mod tests {
    use super::is_likely_english_prose;

    #[test]
    fn english_with_names_and_typos_counts() {
        assert!(is_likely_english_prose("Hey Rahul, can you check this before the meeting".into()));
        assert!(is_likely_english_prose("Their going to recieve the files tomorow.".into()));
        assert!(is_likely_english_prose("ok".into()));
    }

    #[test]
    fn a_text_started_from_scratch_counts_from_its_first_word() {
        assert!(is_likely_english_prose("Hello".into()));
        assert!(is_likely_english_prose("I".into()));
        assert!(is_likely_english_prose("The".into()));
        assert!(is_likely_english_prose("Thanks Rahul".into()));
    }

    #[test]
    fn tokens_code_and_other_languages_do_not() {
        assert!(!is_likely_english_prose("".into()));
        assert!(!is_likely_english_prose("Rahul".into()));
        assert!(!is_likely_english_prose("xk9-qzt-7fpwq2Lm_aZ0bq8Vv3nT".into()));
        assert!(!is_likely_english_prose("aap kaise ho bhai kal milte hain".into()));
        assert!(!is_likely_english_prose("sk-test-usr-9fQ2xLm0_a7ZpKe4WbT1vNq8Rj3".into()));
    }
}
