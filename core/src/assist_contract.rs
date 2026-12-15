//! The AssistProvider port and its result envelope. Providers only ever see sentence ids and text; they never
//! produce offsets. Apple FM and the HTTP providers implement the trait in Swift.

use crate::assist_mapping::StructureViolation;
use crate::diagnostic::Diagnostic;

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum AssistTask {
    SentenceSuggest,
}

impl AssistTask {
    pub fn id(self) -> &'static str {
        match self {
            AssistTask::SentenceSuggest => "sentence_suggest",
        }
    }
}

/// Ties a result to the field, the exact snapshot revision and the request. In addition to the host's
/// element and content gate, never a replacement for it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AssistCorrelation {
    pub field_id: String,
    pub revision: u64,
    pub request_id: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AssistSentence {
    /// Ignored for a context sentence.
    pub sentence_id: u32,
    pub text: String,
    #[uniffi(default = false)]
    pub is_context: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AssistRequest {
    pub correlation: AssistCorrelation,
    pub task: AssistTask,
    pub instructions: String,
    pub sentences: Vec<AssistSentence>,
    pub max_output_tokens: u32,
}

/// One provider item. `rewrite` None or empty means "no suggestion for this sentence".
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AssistItem {
    pub sentence_id: u32,
    pub rewrite: Option<String>,
    pub category: String,
}

/// Token counts are None when the provider does not report them; the core then estimates from characters.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AssistResponse {
    pub model: String,
    pub items: Vec<AssistItem>,
    pub input_tokens: Option<u32>,
    pub output_tokens: Option<u32>,
}

/// Error variants carry no provider text: error bodies can echo user input.
#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum ProviderError {
    #[error("provider unavailable")]
    Unavailable,
    #[error("consent required for this destination")]
    ConsentRequired,
    #[error("no usable credential")]
    CredentialUnavailable,
    #[error("context exceeded")]
    ContextExceeded,
    #[error("refused")]
    Refused,
    #[error("schema violation")]
    SchemaViolation,
    #[error("timeout")]
    Timeout,
    #[error("cancelled")]
    Cancelled,
    #[error("transport")]
    Transport,
}

impl From<uniffi::UnexpectedUniFFICallbackError> for ProviderError {
    fn from(_: uniffi::UnexpectedUniFFICallbackError) -> Self {
        ProviderError::Transport
    }
}

/// A generative provider. `generate` blocks on a core-owned call thread; `cancel` may arrive from any thread
/// while it runs and must make it return promptly. The core ignores any result that arrives after cancel or
/// timeout.
#[uniffi::export(with_foreign)]
pub trait AssistProvider: Send + Sync {
    fn provider_id(&self) -> String;
    fn generate(&self, request: AssistRequest) -> Result<AssistResponse, ProviderError>;
    fn cancel(&self, request_id: u64);
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum SuggestionSource {
    Assist { provider_id: String, model: String, task: AssistTask },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PauseReason {
    DailyRequestCap,
    DailyTokenBudget,
}

/// Why a delivered result carries no suggestions, when it doesn't. Paused is the visible budget notice.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum AssistOutcome {
    Completed,
    NothingToSend,
    /// The field uses the Technical Writing profile, where automatic AI rewriting is off by default.
    OffInTechnicalProfile,
    Paused { reason: PauseReason },
    TimedOut,
    SchemaViolation,
    ProviderFailed { error: ProviderError },
}

/// A sentence of the result's text that has an answer, shown or clean.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct AnsweredSpan {
    pub utf16_start: u32,
    pub utf16_end: u32,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct AssistResult {
    pub revision: u64,
    pub correlation: AssistCorrelation,
    pub source: SuggestionSource,
    pub outcome: AssistOutcome,
    /// Whole-sentence diagnostics (rule_id None) in UTF-16 ranges of the snapshot of `revision`.
    pub diagnostics: Vec<Diagnostic>,
    pub sentences_sent: u32,
    pub rejected_no_op: u32,
    pub rejected_protected_token: u32,
    pub rejected_invalid_range: u32,
    /// Rewrites refused by the reject-only guards, by reason.
    pub rejected_name: u32,
    pub rejected_hedge: u32,
    pub rejected_dialect: u32,
    pub rejected_neighbour: u32,
    pub skipped_over_input_cap: u32,
    pub input_tokens: u32,
    pub output_tokens: u32,
    pub tokens_estimated: bool,
    pub provider_ms: u32,
    /// True when the first answer failed structure validation and this result is from the one repair attempt.
    pub repair_attempted: bool,
    pub answered: Vec<AnsweredSpan>,
    /// Sentences still waiting for an answer.
    pub waiting_sentences: u32,
    /// Sentences answered from the cache rather than this result's request.
    pub sentences_reused: u32,
    /// The revision whose text built this result's request; 0 for a result delivered at a submit or a pause.
    pub sent_for_revision: u64,
}

/// Instructions shared by every provider so results are comparable across providers.
#[uniffi::export]
pub fn assist_instructions(task: AssistTask) -> String {
    match task {
        AssistTask::SentenceSuggest => concat!(
            "You find and fix mistakes in English sentences. ",
            "The lines are the writer's whole message, in order: read all of them before judging any one, and use the surrounding lines to decide what an unclear word or abbreviation means. Lines marked [context] are only there to help you understand: never return a result for them. ",
            "A mistake is a wrong or missing word, a wrong word form, broken grammar, wrong agreement or tense, or meaning that is unclear or contradicts itself. ",
            "Check each sentence for: pronoun case (as the subject of a verb use I, he, she, we, they and put I last, as in \"She and I left\"; after a preposition such as between, to, for or with, or as an object, use me, him, her, us, them, as in \"between you and me\"), subject-verb agreement, verb tenses and irregular verbs, plurals, and confused words such as their/they're/there, your/you're, its/it's and whose/who's. ",
            "For each numbered sentence return its id, a rewrite only if the sentence has a mistake, otherwise an empty rewrite, and one category: word_choice for a wrong word, fluency for grammar, agreement, tense or a missing word, clarity for unclear meaning. ",
            "A correct sentence gets an empty rewrite even if it could be worded differently or better: never change style, tone, formality or word choice that is already correct. ",
            "When you fix a mistake, change only what the mistake needs and keep the rest of the writer's wording. ",
            "Keep the meaning. ",
            "Keep every number, URL, @mention, emoji and `code` span exactly as written. ",
            "Never merge or split sentences."
        )
        .to_string(),
    }
}

/// The single repair attempt: the same request, with the instructions extended by why the last answer was
/// rejected. The reason is fixed text chosen by the core, never provider output.
pub fn repair_instructions(task: AssistTask, violation: Option<StructureViolation>, sentence_count: usize) -> String {
    let reason = match violation {
        None => "it did not match the required format",
        Some(StructureViolation::UnknownSentenceId) => "it used a sentence id that was not in the input",
        Some(StructureViolation::RepeatedSentenceId) => "it returned the same sentence id more than once",
        Some(StructureViolation::UnknownCategory) => "it used a category that is not in the list",
        Some(StructureViolation::RewriteTooLong) => "a rewrite was far longer than its sentence",
    };
    format!(
        "{} Your previous answer was rejected because {reason}. Return at most one item for each sentence id from 0 to {}, \
         each id once, and nothing else.",
        assist_instructions(task),
        sentence_count.saturating_sub(1)
    )
}

pub const CATEGORIES: [&str; 5] = ["clarity", "tone", "conciseness", "word_choice", "fluency"];

/// The user message every provider sends: one line per sentence, numbered or marked as context.
#[uniffi::export]
pub fn assist_prompt(sentences: Vec<AssistSentence>) -> String {
    sentences
        .iter()
        .map(|sentence| if sentence.is_context { format!("[context] {}", sentence.text) } else { format!("[{}] {}", sentence.sentence_id, sentence.text) })
        .collect::<Vec<_>>()
        .join("\n")
}
