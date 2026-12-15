//! Sentence segmentation for AI requests: UAX #29 sentence bounds, trimmed, reported in UTF-16 offsets of the
//! exact snapshot so a whole-sentence diagnostic can be built without trusting any offset from a model.

use unicode_segmentation::UnicodeSegmentation;

const TERMINATORS: [char; 4] = ['.', '!', '?', '\u{2026}'];
const CLOSERS: [char; 6] = ['"', '\'', ')', ']', '\u{201D}', '\u{2019}'];
/// UAX #29 breaks after these when a capitalised word follows ("Dr. Okafor"); sentence-final ones such as
/// "etc." or "Inc." are left out because they often do end a sentence.
const NON_TERMINAL_ABBREVIATIONS: [&str; 11] = ["mr.", "mrs.", "ms.", "dr.", "prof.", "st.", "sr.", "jr.", "e.g.", "i.e.", "vs."];

/// One sentence of a snapshot. `text` is exactly the snapshot text at `[utf16_start, utf16_end)`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Sentence {
    pub utf16_start: u32,
    pub utf16_end: u32,
    pub text: String,
    /// Ends in terminal punctuation or is followed by a line break; only complete sentences are sent to AI.
    pub complete: bool,
}

pub fn segment_sentences(snapshot: &str) -> Vec<Sentence> {
    let mut sentences = Vec::new();
    for (byte_start, bound) in merged_bounds(snapshot) {
        let trimmed_start = bound.len() - bound.trim_start().len();
        let text = bound.trim();
        if text.is_empty() {
            continue;
        }
        let byte_begin = byte_start + trimmed_start;
        let utf16_start = snapshot[..byte_begin].encode_utf16().count() as u32;
        let utf16_end = utf16_start + text.encode_utf16().count() as u32;
        let trailing = &bound[trimmed_start + text.len()..];
        sentences.push(Sentence {
            utf16_start,
            utf16_end,
            text: text.to_string(),
            complete: ends_with_terminator(text) || trailing.contains('\n'),
        });
    }
    sentences
}

pub(crate) fn ends_with_terminator(text: &str) -> bool {
    text.trim_end_matches(CLOSERS).ends_with(TERMINATORS)
}

/// UAX #29 bounds, with a bound that ends in a title or Latin abbreviation joined to the next one on the same line.
fn merged_bounds(snapshot: &str) -> Vec<(usize, &str)> {
    let mut merged: Vec<(usize, &str)> = Vec::new();
    let mut join_next = false;
    for (byte_start, bound) in snapshot.split_sentence_bound_indices() {
        match merged.last_mut() {
            Some((start, previous)) if join_next => *previous = &snapshot[*start..byte_start + bound.len()],
            _ => merged.push((byte_start, bound)),
        }
        let last_word = bound.trim_end().rsplit(char::is_whitespace).next().unwrap_or_default().to_lowercase();
        join_next = !bound.contains('\n') && NON_TERMINAL_ABBREVIATIONS.contains(&last_word.as_str());
    }
    merged
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::utf16_mapping::utf16_substring;

    #[test]
    fn ranges_are_exact_utf16_and_trimmed() {
        let text = "  Caf\u{e9} opens at 9.30 today. \u{1F44D}\u{1F3FD} Is it \"ready?\" Still typ";
        let sentences = segment_sentences(text);
        assert_eq!(sentences.len(), 3);
        for sentence in &sentences {
            assert_eq!(utf16_substring(text, sentence.utf16_start, sentence.utf16_end).as_deref(), Some(sentence.text.as_str()));
        }
        assert_eq!(sentences[0].text, "Caf\u{e9} opens at 9.30 today.");
        assert_eq!(sentences[0].utf16_start, 2);
        assert!(sentences[0].complete && sentences[1].complete);
        assert!(!sentences[2].complete, "trailing fragment is still being typed");
    }

    #[test]
    fn line_break_completes_a_sentence_without_punctuation() {
        let sentences = segment_sentences("Shopping list\nMilk and eggs");
        assert_eq!(sentences.iter().map(|sentence| sentence.complete).collect::<Vec<_>>(), vec![true, false]);
        assert_eq!(sentences[0].text, "Shopping list");
    }

    #[test]
    fn empty_and_whitespace_snapshots_have_no_sentences() {
        assert!(segment_sentences("").is_empty());
        assert!(segment_sentences(" \n\t ").is_empty());
    }

    #[test]
    fn titles_and_latin_abbreviations_do_not_end_a_sentence() {
        let text = "We met with Dr. Okafor at Mount Sinai. Dear Ms. Adeyemi, thanks. Use tabs, e.g. in Makefiles. Done.";
        let sentences = segment_sentences(text);
        let texts: Vec<&str> = sentences.iter().map(|sentence| sentence.text.as_str()).collect();
        assert_eq!(texts, vec!["We met with Dr. Okafor at Mount Sinai.", "Dear Ms. Adeyemi, thanks.", "Use tabs, e.g. in Makefiles.", "Done."]);
        for sentence in &sentences {
            assert_eq!(utf16_substring(text, sentence.utf16_start, sentence.utf16_end).as_deref(), Some(sentence.text.as_str()));
        }
    }

    #[test]
    fn an_abbreviation_at_the_end_of_the_text_or_a_line_still_ends_the_sentence() {
        let texts: Vec<String> = segment_sentences("Ask Dr.\nThen go.").into_iter().map(|sentence| sentence.text).collect();
        assert_eq!(texts, vec!["Ask Dr.", "Then go."]);
        assert_eq!(segment_sentences("Call the Dr.").len(), 1);
    }
}
