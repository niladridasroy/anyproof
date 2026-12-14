//! The red layer's instructions ask for mistakes only, so a correct sentence is never reworded for style.

use wa_core::assist_contract::*;

#[test]
fn sentence_suggest_instructions_ask_for_mistakes_only() {
    let instructions = assist_instructions(AssistTask::SentenceSuggest);
    assert!(instructions.contains("empty rewrite"));
    assert!(instructions.contains("mistake"));
    assert!(!instructions.contains("clarity, tone, conciseness, word choice and fluency"));
    for category in ["word_choice", "fluency", "clarity"] {
        assert!(instructions.contains(category) && CATEGORIES.contains(&category), "category {category}");
    }
}
