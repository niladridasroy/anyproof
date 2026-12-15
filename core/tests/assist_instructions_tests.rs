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

#[test]
fn instructions_say_context_lines_get_no_result() {
    let instructions = assist_instructions(AssistTask::SentenceSuggest);
    assert!(instructions.contains("Lines marked [context] are only there to help you understand: never return a result for them."));
}

#[test]
fn assist_prompt_marks_context_lines() {
    let line = |sentence_id: u32, text: &str, is_context: bool| AssistSentence { sentence_id, text: text.into(), is_context };
    let prompt = assist_prompt(vec![line(7, "Hi all.", true), line(0, "We was happy.", false), line(9, "Bye.", true)]);
    assert_eq!(prompt, "[context] Hi all.\n[0] We was happy.\n[context] Bye.");
}
