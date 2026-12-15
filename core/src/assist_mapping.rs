//! Turns a provider response into whole-sentence diagnostics against the exact snapshot that was segmented.
//! The provider's structure is validated first (every provider, strict or not); then each rewrite passes the
//! no-op rule, the protected-token guard and `validate_range`, or is counted as rejected.

use crate::assist_contract::{AssistItem, CATEGORIES};
use crate::assist_faithfulness::preserves_protected_tokens;
use crate::assist_guards::{guard_rejection, GuardRejection, GuardSet};
use crate::diagnostic::{Diagnostic, TextEdit};
use crate::edit_validation::validate_range;
use crate::sentence_segmenter::Sentence;
use std::collections::HashSet;

/// Rough characters per token, used to bound rewrite length when only a token limit is known.
pub const CHARS_PER_TOKEN: u32 = 4;

#[derive(Debug, Default, PartialEq)]
pub struct MappedSuggestions {
    pub diagnostics: Vec<Diagnostic>,
    pub rejected_no_op: u32,
    pub rejected_protected_token: u32,
    pub rejected_invalid_range: u32,
    pub rejected_name: u32,
    pub rejected_hedge: u32,
    pub rejected_dialect: u32,
    pub rejected_neighbour: u32,
    /// What happened to each item's rewrite, by sentence id, for measurement; never shown to the user.
    pub verdicts: Vec<(u32, SuggestionVerdict)>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SuggestionVerdict {
    NoSuggestion,
    NoOp,
    ProtectedToken,
    Guard(GuardRejection),
    InvalidRange,
    Shown,
}

/// Why a response's structure was rejected. Carries no provider text, so it can go back into a repair prompt.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StructureViolation {
    UnknownSentenceId,
    RepeatedSentenceId,
    UnknownCategory,
    RewriteTooLong,
}

/// Validates `items` against the sentences that were sent. `lines` holds every sentence sent, context included,
/// and `checked[id]` is the index in `lines` of sentence `id`. Any structural violation (unknown or repeated id,
/// unknown category, rewrite over the output cap) rejects the whole response.
pub fn map_suggestions(snapshot: &str, lines: &[Sentence], checked: &[usize], items: &[AssistItem], max_output_tokens: u32, guards: GuardSet)
    -> Result<MappedSuggestions, StructureViolation> {
    let max_rewrite_chars = (max_output_tokens.saturating_mul(CHARS_PER_TOKEN)) as usize;
    let mut seen = HashSet::new();
    for item in items {
        if item.sentence_id as usize >= checked.len() {
            return Err(StructureViolation::UnknownSentenceId);
        }
        if !seen.insert(item.sentence_id) {
            return Err(StructureViolation::RepeatedSentenceId);
        }
        if !CATEGORIES.contains(&item.category.as_str()) {
            return Err(StructureViolation::UnknownCategory);
        }
        if item.rewrite.as_deref().map_or(0, |rewrite| rewrite.chars().count()) > max_rewrite_chars {
            return Err(StructureViolation::RewriteTooLong);
        }
    }
    let units: Vec<u16> = snapshot.encode_utf16().collect();
    let mut mapped = MappedSuggestions::default();
    for item in items {
        let Some(rewrite) = item.rewrite.as_deref().map(str::trim).filter(|rewrite| !rewrite.is_empty()) else {
            mapped.verdicts.push((item.sentence_id, SuggestionVerdict::NoSuggestion));
            continue;
        };
        let position = checked[item.sentence_id as usize];
        let sentence = &lines[position];
        if rewrite == sentence.text {
            mapped.rejected_no_op += 1;
            mapped.verdicts.push((item.sentence_id, SuggestionVerdict::NoOp));
            continue;
        }
        if !preserves_protected_tokens(&sentence.text, rewrite) {
            mapped.rejected_protected_token += 1;
            mapped.verdicts.push((item.sentence_id, SuggestionVerdict::ProtectedToken));
            continue;
        }
        let neighbours: Vec<&str> = [position.checked_sub(1), Some(position + 1)]
            .into_iter()
            .flatten()
            .filter_map(|neighbour| lines.get(neighbour).map(|sentence| sentence.text.as_str()))
            .collect();
        if let Some(rejection) = guard_rejection(&sentence.text, rewrite, &neighbours, guards) {
            *match rejection {
                GuardRejection::Name => &mut mapped.rejected_name,
                GuardRejection::Hedge => &mut mapped.rejected_hedge,
                GuardRejection::Dialect => &mut mapped.rejected_dialect,
                GuardRejection::Neighbour => &mut mapped.rejected_neighbour,
            } += 1;
            mapped.verdicts.push((item.sentence_id, SuggestionVerdict::Guard(rejection)));
            continue;
        }
        let edit = TextEdit {
            utf16_start: sentence.utf16_start,
            utf16_end: sentence.utf16_end,
            original: sentence.text.clone(),
            replacement: rewrite.to_string(),
        };
        if validate_range(&units, edit.utf16_start, edit.utf16_end, &edit.original, Some(&edit.replacement)).is_err() {
            mapped.rejected_invalid_range += 1;
            mapped.verdicts.push((item.sentence_id, SuggestionVerdict::InvalidRange));
            continue;
        }
        mapped.verdicts.push((item.sentence_id, SuggestionVerdict::Shown));
        mapped.diagnostics.push(Diagnostic {
            utf16_start: edit.utf16_start,
            utf16_end: edit.utf16_end,
            original: edit.original.clone(),
            kind: format!("ai.{}", item.category),
            message: String::new(),
            edits: vec![edit],
            rule_id: None,
        });
    }
    Ok(mapped)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sentence_segmenter::segment_sentences;
    use crate::utf16_mapping::utf16_substring;

    fn item(sentence_id: u32, rewrite: &str, category: &str) -> AssistItem {
        AssistItem { sentence_id, rewrite: Some(rewrite.to_string()), category: category.to_string() }
    }

    const SNAPSHOT: &str = "\u{1F44B} Hi all. The meeting it is at 10:30 in room 4. We was very really happy. Fine.";

    #[test]
    fn maps_whole_sentence_edits_with_exact_original() {
        let sent = segment_sentences(SNAPSHOT);
        let items = vec![
            item(1, "The meeting is at 10:30 in room 4.", "fluency"),
            item(2, "We were very happy.", "word_choice"),
            AssistItem { sentence_id: 3, rewrite: None, category: "clarity".into() },
        ];
        let mapped = map_suggestions(SNAPSHOT, &sent, &(0..sent.len()).collect::<Vec<_>>(), &items, 100, GuardSet::ALL).unwrap();
        assert_eq!(mapped.diagnostics.len(), 2);
        for diagnostic in &mapped.diagnostics {
            assert_eq!(diagnostic.rule_id, None);
            assert_eq!(utf16_substring(SNAPSHOT, diagnostic.utf16_start, diagnostic.utf16_end).unwrap(), diagnostic.original);
            assert_eq!(diagnostic.edits[0].original, diagnostic.original);
            assert_eq!((diagnostic.edits[0].utf16_start, diagnostic.edits[0].utf16_end), (diagnostic.utf16_start, diagnostic.utf16_end));
        }
        assert_eq!(mapped.diagnostics[0].kind, "ai.fluency");
    }

    #[test]
    fn drops_no_ops_and_protected_token_changes() {
        let sent = segment_sentences(SNAPSHOT);
        let items = vec![
            item(0, "\u{1F44B} Hi all.", "tone"),
            item(1, "The meeting is at 11:30 in room 4.", "fluency"),
            item(2, " We was very really happy. ", "fluency"),
        ];
        let mapped = map_suggestions(SNAPSHOT, &sent, &(0..sent.len()).collect::<Vec<_>>(), &items, 100, GuardSet::ALL).unwrap();
        assert!(mapped.diagnostics.is_empty());
        assert_eq!((mapped.rejected_no_op, mapped.rejected_protected_token), (2, 1));
    }

    #[test]
    fn rejects_structurally_invalid_responses_whole() {
        let sent = segment_sentences(SNAPSHOT);
        assert_eq!(map_suggestions(SNAPSHOT, &sent, &(0..sent.len()).collect::<Vec<_>>(), &[item(9, "x", "tone")], 100, GuardSet::ALL), Err(StructureViolation::UnknownSentenceId));
        assert_eq!(map_suggestions(SNAPSHOT, &sent, &(0..sent.len()).collect::<Vec<_>>(), &[item(1, "x", "tone"), item(1, "y", "tone")], 100, GuardSet::ALL),
                   Err(StructureViolation::RepeatedSentenceId));
        assert_eq!(map_suggestions(SNAPSHOT, &sent, &(0..sent.len()).collect::<Vec<_>>(), &[item(1, "x", "grammar")], 100, GuardSet::ALL), Err(StructureViolation::UnknownCategory));
        assert_eq!(map_suggestions(SNAPSHOT, &sent, &(0..sent.len()).collect::<Vec<_>>(), &[item(1, "a long rewrite", "tone")], 2, GuardSet::ALL), Err(StructureViolation::RewriteTooLong));
    }

    #[test]
    fn a_sentence_list_from_another_snapshot_fails_range_validation() {
        let sent = segment_sentences("Other text here. We was happy.");
        let mapped = map_suggestions(SNAPSHOT, &sent, &(0..sent.len()).collect::<Vec<_>>(), &[item(1, "We were happy.", "fluency")], 100, GuardSet::ALL).unwrap();
        assert_eq!((mapped.diagnostics.len(), mapped.rejected_invalid_range), (0, 1));
    }

    #[test]
    fn an_item_for_a_context_line_is_an_unknown_sentence_id() {
        let snapshot = "One here. Two here. Three here.";
        let lines = segment_sentences(snapshot);
        assert_eq!(map_suggestions(snapshot, &lines, &[1], &[item(1, "x", "tone")], 100, GuardSet::ALL), Err(StructureViolation::UnknownSentenceId));
    }

    #[test]
    fn the_neighbour_guard_sees_context_lines() {
        let snapshot = "She say the trial results looks promising. Okafor at Mount Sinai yesterday. Fine.";
        let lines = segment_sentences(snapshot);
        let guards = GuardSet { name: false, ..GuardSet::ALL };
        let mapped = map_suggestions(snapshot, &lines, &[1], &[item(0, "She said the trial results look promising.", "fluency")], 100, guards).unwrap();
        assert_eq!((mapped.diagnostics.len(), mapped.rejected_neighbour), (0, 1));
    }
}
