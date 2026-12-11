//! Every diagnostic range, on generated text full of UTF-16 edge cases, maps back to exactly the text
//! Harper flagged, and never splits a surrogate pair.

use proptest::prelude::*;
use proptest::test_runner::{Config, TestRunner};
use std::cell::{Cell, RefCell};
use wa_core::harper_grammar_engine::{GrammarEngine, HarperGrammarEngine};
use wa_core::utf16_mapping::{utf16_substring, Utf16Mapping};

const CASES: u32 = 10_000;

/// Pieces chosen to trigger Harper lints next to every awkward UTF-16 shape.
const PIECES: [&str; 30] = [
    "teh", "the the", "a apple", "its a", "should of", "recieve", "Their is", "she don't", "word", "fine",
    " ", " ", ". ", ", ", "\r\n", "\n",
    "\u{1F44D}\u{1F3FD}",
    "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}",
    "\u{1F1EE}\u{1F1F3}",
    "e\u{0301}", "\u{00E9}", "\u{65E5}\u{672C}\u{8A9E}", "\u{30C6}\u{30B9}\u{30C8}",
    "\u{FFFF}", "\u{10000}", "\u{10FFFF}", "\u{D7FF}", "\u{E000}", "\u{FEFF}", "\u{200B}",
];

fn generated_text() -> impl Strategy<Value = String> {
    prop::collection::vec(prop::sample::select(PIECES.to_vec()), 0..40).prop_map(|pieces| pieces.concat())
}

#[test]
fn diagnostic_ranges_round_trip() {
    let engine = RefCell::new(HarperGrammarEngine::new());
    let diagnostics_seen = Cell::new(0usize);
    let after_non_bmp = Cell::new(0usize);
    let mut runner = TestRunner::new(Config { cases: CASES, ..Config::default() });
    let outcome = runner.run(&generated_text(), |text| {
        let (diagnostics, rejected, rejected_edits) = engine.borrow_mut().check(&text);
        prop_assert_eq!(rejected, 0);
        prop_assert_eq!(rejected_edits, 0);
        let utf16_length = Utf16Mapping::new(&text).utf16_length();
        for diagnostic in &diagnostics {
            prop_assert!(diagnostic.utf16_start <= diagnostic.utf16_end && diagnostic.utf16_end <= utf16_length);
            let at_range = utf16_substring(&text, diagnostic.utf16_start, diagnostic.utf16_end);
            prop_assert_eq!(at_range.as_deref(), Some(diagnostic.original.as_str()));
            for edit in &diagnostic.edits {
                let at_edit = utf16_substring(&text, edit.utf16_start, edit.utf16_end);
                prop_assert_eq!(at_edit.as_deref(), Some(edit.original.as_str()));
            }
            let prefix = utf16_substring(&text, 0, diagnostic.utf16_start).unwrap_or_default();
            if prefix.chars().any(|character| character.len_utf16() == 2) {
                after_non_bmp.set(after_non_bmp.get() + 1);
            }
        }
        diagnostics_seen.set(diagnostics_seen.get() + diagnostics.len());
        Ok(())
    });
    println!("cases={CASES} diagnostics_seen={} after_non_bmp={}", diagnostics_seen.get(), after_non_bmp.get());
    outcome.unwrap();
    // The property only means something if Harper actually flagged text that sits after surrogate pairs.
    assert!(diagnostics_seen.get() > 1_000);
    assert!(after_non_bmp.get() > 100);
}

proptest! {
    #![proptest_config(ProptestConfig { cases: CASES, ..ProptestConfig::default() })]

    #[test]
    fn char_spans_round_trip(text in generated_text(), start_fraction in 0.0f64..1.0, length_fraction in 0.0f64..1.0) {
        let characters: Vec<char> = text.chars().collect();
        let start = (characters.len() as f64 * start_fraction) as usize;
        let end = start + ((characters.len() - start) as f64 * length_fraction) as usize;
        let (utf16_start, utf16_end) = Utf16Mapping::new(&text).utf16_range(start, end).unwrap();
        let expected: String = characters[start..end].iter().collect();
        prop_assert_eq!(utf16_substring(&text, utf16_start, utf16_end), Some(expected));
    }
}
