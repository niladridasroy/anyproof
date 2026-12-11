//! First-filter faithfulness guard: a rewrite must keep every protected token of its sentence (numbers, URLs,
//! @mentions, emoji, code spans, identifier-shaped words) exactly, and add none. Meaning, entities, negation and tone are evaluated
//! separately; passing this guard is not evidence of a faithful rewrite.

use crate::assist_guards::{guard_rejection, GuardSet};
use crate::technical_profile::is_identifier_shaped;
use regex::Regex;
use std::sync::OnceLock;

/// Alternation order matters: code spans and URLs are matched whole before the numbers inside them.
const PROTECTED_PATTERN: &str = concat!(
    r"`[^`]+`",
    r"|(?:https?://|www\.)[^\s]+",
    r"|@[\w.-]*\w",
    r"|\d+(?:[.,:/]\d+)*",
    r"|\p{Extended_Pictographic}(?:[\x{FE0F}\x{1F3FB}-\x{1F3FF}]|\x{200D}\p{Extended_Pictographic})*",
);

fn protected_regex() -> &'static Regex {
    static REGEX: OnceLock<Regex> = OnceLock::new();
    REGEX.get_or_init(|| Regex::new(PROTECTED_PATTERN).expect("protected-token pattern compiles"))
}

/// Protected tokens in order, with trailing sentence punctuation stripped from URLs.
pub fn protected_tokens(text: &str) -> Vec<&str> {
    protected_regex()
        .find_iter(text)
        .map(|found| {
            let token = found.as_str();
            if token.starts_with('`') { token } else { token.trim_end_matches(['.', ',', ';', ':', '!', '?', ')']) }
        })
        .collect()
}

/// True when `rewrite` holds the same multiset of protected tokens as `original`, keeps every backtick, and keeps
/// every identifier-shaped word verbatim. A sentence with an unmatched backtick (a code span cut by sentence
/// splitting) cannot be checked, so every rewrite of it is refused.
pub fn preserves_protected_tokens(original: &str, rewrite: &str) -> bool {
    let original_backticks = original.matches('`').count();
    if original_backticks % 2 == 1 || rewrite.matches('`').count() != original_backticks {
        return false;
    }
    let rewrite_identifiers: Vec<&str> = identifier_words(rewrite).collect();
    if !identifier_words(original).all(|identifier| rewrite_identifiers.contains(&identifier)) {
        return false;
    }
    let mut before = protected_tokens(original);
    let mut after = protected_tokens(rewrite);
    before.sort_unstable();
    after.sort_unstable();
    before == after
}

/// Code-like words outside backticks (`AHash`, `max_retries`, `serde::de`, `HTTP2`), without surrounding
/// punctuation, Markdown `_emphasis_` underscores or a possessive.
fn identifier_words(text: &str) -> impl Iterator<Item = &str> {
    text.split_whitespace()
        .map(|word| word.trim_matches(|character: char| !character.is_alphanumeric()))
        .map(|word| word.strip_suffix("'s").or_else(|| word.strip_suffix("\u{2019}s")).unwrap_or(word))
        .filter(|word| word.chars().any(char::is_alphabetic) && is_identifier_shaped(word) && !is_dotted_abbreviation(word))
}

/// "e.g", "i.e", "a.k.a": prose abbreviations, not code.
fn is_dotted_abbreviation(word: &str) -> bool {
    word.contains('.') && word.split('.').all(|part| (1..=2).contains(&part.len()) && part.chars().all(|character| character.is_ascii_lowercase()))
}

/// Words that make a clause negative; "n't" endings count too.
const NEGATIONS: [&str; 9] = ["not", "no", "nor", "neither", "nobody", "nothing", "nowhere", "without", "cannot"];

fn is_negative(text: &str) -> bool {
    text.split(|character: char| !(character.is_alphanumeric() || character == '\'' || character == '\u{2019}'))
        .map(|word| word.to_lowercase().replace('\u{2019}', "'"))
        .any(|word| NEGATIONS.contains(&word.as_str()) || word.ends_with("n't"))
}

/// The recheck for a rewrite the host changed after the session's checks ran (its grammar settle): the final text
/// must still keep every protected token, pass every reject-only guard, and keep the original's negation. Settling
/// edits within one sentence, so the neighbour guard has no new text to catch and runs without neighbours.
#[uniffi::export]
pub fn settled_rewrite_is_faithful(original: String, rewrite: String) -> bool {
    preserves_protected_tokens(&original, &rewrite)
        && guard_rejection(&original, &rewrite, &[], GuardSet::ALL).is_none()
        && is_negative(&original) == is_negative(&rewrite)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_each_protected_kind() {
        let text = "Ask @dana.k about `cargo test` at https://example.com/a?b=1. It costs 1,250.50 on 12/03 \u{1F44D}\u{1F3FD}.";
        assert_eq!(
            protected_tokens(text),
            vec!["@dana.k", "`cargo test`", "https://example.com/a?b=1", "1,250.50", "12/03", "\u{1F44D}\u{1F3FD}"]
        );
    }

    #[test]
    fn rejects_altered_dropped_or_added_tokens() {
        let original = "Send 3 files to @sam by 10:30 \u{1F680}.";
        assert!(preserves_protected_tokens(original, "By 10:30, send @sam 3 files \u{1F680}."));
        assert!(!preserves_protected_tokens(original, "Send three files to @sam by 10:30 \u{1F680}."));
        assert!(!preserves_protected_tokens(original, "Send 3 files to Sam by 10:30 \u{1F680}."));
        assert!(!preserves_protected_tokens(original, "Send 3 files to @sam by 10:30."));
        assert!(!preserves_protected_tokens(original, "Send 3 files to @sam by 10:30 on day 2 \u{1F680}."));
        assert!(!preserves_protected_tokens("Run `make all` now.", "Run `make` now."));
        assert!(!preserves_protected_tokens("See www.example.com today.", "See example.com today."));
    }

    #[test]
    fn code_spans_cut_by_sentence_splitting_and_identifiers_are_protected() {
        assert!(!preserves_protected_tokens("Wrap it with the `rusty_fork_test!", "Wrap it with the `rusty_fork_test! macro."));
        assert!(!preserves_protected_tokens("` macro which only allows static storage.", "macro which only allows static storage."));
        assert!(!preserves_protected_tokens("Unlike the library's `thread_local!` macro.", "Unlike the library's thread_local! macro."));
        assert!(!preserves_protected_tokens("AHash does *not* have a fixed standard.", "Hash does not have a fixed standard."));
        assert!(!preserves_protected_tokens("Set max_retries to a higher value.", "Set the retry limit higher."));
        assert!(preserves_protected_tokens("The AHash crate's output is not fixed.", "AHash's output is not fixed."));
        assert!(preserves_protected_tokens("Call `fooBar` before you exits.", "Call `fooBar` before you exit."));
        assert!(preserves_protected_tokens("Code that _must_ be shared, a.k.a common code.", "Code that must be shared, also known as common code."));
    }

    #[test]
    fn sentences_without_tokens_accept_any_token_free_rewrite() {
        assert!(preserves_protected_tokens("This is very really good.", "This is excellent."));
    }

    #[test]
    fn settled_rewrites_are_rechecked_against_the_original() {
        let check = |original: &str, rewrite: &str| settled_rewrite_is_faithful(original.into(), rewrite.into());
        assert!(check("Me and him goes to the market yesterday and buyed three apple.",
                      "He and I went to the market yesterday and bought three apples."));
        assert!(check("They doesn't know your number yet.", "They don't know your number yet."));
        assert!(!check("The build is not ready yet.", "The build is ready yet."));
        assert!(!check("The build is ready.", "The build isn't ready."));
        assert!(!check("Send 3 files to Priya by 10:30.", "Send three files to Priya by 10:30."));
        assert!(!check("Ask Priya about it.", "Ask her about it."));
        assert!(!check("It might rain later.", "It will rain later."));
        assert!(!check("Run `make all` now.", "Run make all now."));
    }
}
