//! AnyProof's checking core: Harper grammar checking behind a host-independent contract, with UTF-16 ranges and revision
//! tagging, exported to Swift through UniFFI.

uniffi::setup_scaffolding!();

mod assist_batch_run;
pub mod assist_budget;
pub mod assist_contract;
pub mod assist_credentials;
pub mod assist_faithfulness;
pub mod assist_guards;
pub mod assist_fixtures;
pub mod assist_mapping;
pub mod assist_mock_provider;
pub mod assist_replay;
pub mod assist_scheduler;
pub mod assist_session;
pub mod diagnostic;
pub mod edit_validation;
pub mod english_variant;
pub mod harper_grammar_engine;
pub mod language_check;
pub mod proofread_session;
pub mod sentence_segmenter;
pub mod technical_profile;
pub mod utf16_mapping;

use diagnostic::CheckResult;
use english_variant::EnglishVariant;
use harper_grammar_engine::{GrammarEngine, HarperGrammarEngine};
use std::sync::Mutex;

/// Synchronous checking, for hosts that manage revisions themselves.
#[derive(uniffi::Object)]
pub struct GrammarChecker {
    engine: Mutex<HarperGrammarEngine>,
}

#[uniffi::export]
impl GrammarChecker {
    #[uniffi::constructor]
    pub fn new() -> Self {
        Self { engine: Mutex::new(HarperGrammarEngine::new()) }
    }

    /// Accepts the spellings of the writer's English instead of American only.
    #[uniffi::constructor]
    pub fn with_variant(variant: EnglishVariant) -> Self {
        Self { engine: Mutex::new(HarperGrammarEngine::with_dialect(variant.dialect())) }
    }

    pub fn check(&self, text: String, revision: u64) -> CheckResult {
        let (diagnostics, rejected_spans, rejected_edits) = self.engine.lock().expect("engine lock poisoned").check(&text);
        CheckResult { revision, diagnostics, rejected_spans, rejected_edits }
    }
}

impl Default for GrammarChecker {
    fn default() -> Self {
        Self::new()
    }
}
