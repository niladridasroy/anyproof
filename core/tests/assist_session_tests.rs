//! AssistSession contract: correlation and source on every result, cancellation by a newer revision, late
//! results ignored, stale results dropped at delivery, timeouts, schema violations, budgets, resend policies.

use std::sync::{Arc, Condvar, Mutex};
use std::thread;
use std::time::{Duration, Instant};
use wa_core::assist_budget::AssistBudget;
use wa_core::assist_contract::*;
use wa_core::assist_mock_provider::{DeterministicMockProvider, MockBehaviour};
use wa_core::assist_session::{AssistConfig, AssistListener, AssistSession, ResendPolicy};
use wa_core::utf16_mapping::utf16_substring;

const TEXT_ONE: &str = "First sentence is here. Second one, longer here. Third: 42 items.";
const TEXT_TWO: &str = "First sentence is here. Second one, now edited. Third: 42 items.";

#[derive(Default)]
struct Inbox {
    results: Mutex<Vec<AssistResult>>,
    /// While true, the callback blocks (to hold a later result in the delivery queue).
    hold: Mutex<bool>,
    released: Condvar,
}

impl AssistListener for Inbox {
    fn on_assist_result(&self, result: AssistResult) {
        self.results.lock().unwrap().push(result);
        let mut hold = self.hold.lock().unwrap();
        while *hold {
            hold = self.released.wait(hold).unwrap();
        }
    }
}

impl Inbox {
    fn revisions(&self) -> Vec<u64> {
        self.results.lock().unwrap().iter().map(|result| result.revision).collect()
    }
}

fn config(timeout_ms: u32, policy: ResendPolicy, daily_request_cap: u32) -> AssistConfig {
    AssistConfig {
        field_id: "field-1".into(),
        task: AssistTask::SentenceSuggest,
        timeout_ms,
        debounce_ms: 0,
        resend_policy: policy,
        budget: AssistBudget { daily_request_cap, max_input_chars: 2_000, max_output_tokens: 200, daily_token_budget: 100_000 },
        complete_on_idle: false,
        technical_profile: false,
        english_variant: None,
    }
}

fn start(latency_ms: u64, behaviour: MockBehaviour, config: AssistConfig)
    -> (Arc<AssistSession>, Arc<Inbox>, Arc<DeterministicMockProvider>) {
    let provider = Arc::new(DeterministicMockProvider::new(latency_ms, behaviour));
    let inbox = Arc::new(Inbox::default());
    let session = AssistSession::new(provider.clone(), inbox.clone(), config);
    (session, inbox, provider)
}

fn wait_until(condition: impl Fn() -> bool) -> bool {
    let deadline = Instant::now() + Duration::from_secs(5);
    while !condition() && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(2));
    }
    condition()
}

#[test]
fn delivers_whole_sentence_diagnostics_with_correlation_and_source() {
    let (session, inbox, _) = start(0, MockBehaviour::Normal, config(1_000, ResendPolicy::ReRequestUnchanged, 200));
    session.submit(TEXT_ONE.into(), 1).unwrap();
    assert!(wait_until(|| inbox.revisions() == vec![1]));
    let result = inbox.results.lock().unwrap()[0].clone();
    assert_eq!((result.correlation.field_id.as_str(), result.correlation.revision), ("field-1", 1));
    assert!(result.correlation.request_id > 0);
    assert_eq!(result.source, SuggestionSource::Assist { provider_id: "mock".into(), model: "mock-1".into(), task: AssistTask::SentenceSuggest });
    assert_eq!(result.outcome, AssistOutcome::Completed);
    assert_eq!(result.sentences_sent, 3);
    assert!(result.tokens_estimated && result.input_tokens > 0);
    assert!(!result.diagnostics.is_empty());
    for diagnostic in &result.diagnostics {
        assert_eq!(diagnostic.rule_id, None);
        assert_eq!(utf16_substring(TEXT_ONE, diagnostic.utf16_start, diagnostic.utf16_end).unwrap(), diagnostic.original);
        assert_eq!(diagnostic.edits[0].original, diagnostic.original);
    }
}

#[test]
fn newer_revision_cancels_in_flight_request() {
    let (session, inbox, provider) = start(400, MockBehaviour::Normal, config(5_000, ResendPolicy::ReRequestUnchanged, 200));
    session.submit(TEXT_ONE.into(), 1).unwrap();
    assert!(wait_until(|| session.counts().requests == 1));
    session.submit(TEXT_TWO.into(), 2).unwrap();
    assert!(wait_until(|| inbox.revisions() == vec![2]));
    assert_eq!(provider.cancelled_requests().len(), 1);
    assert_eq!(session.counts().cancelled, 1);
}

#[test]
fn late_result_after_cancel_is_ignored() {
    let (session, inbox, _) = start(200, MockBehaviour::IgnoreCancel, config(5_000, ResendPolicy::ReRequestUnchanged, 200));
    session.submit(TEXT_ONE.into(), 1).unwrap();
    assert!(wait_until(|| session.counts().requests == 1));
    session.submit(TEXT_TWO.into(), 2).unwrap();
    assert!(wait_until(|| inbox.revisions() == vec![2] && session.counts().late_ignored == 1));
    assert_eq!(session.counts().cancelled, 1);
}

#[test]
fn result_queued_behind_a_newer_revision_is_dropped_as_stale() {
    let (session, inbox, _) = start(0, MockBehaviour::Normal, config(1_000, ResendPolicy::ReRequestUnchanged, 200));
    *inbox.hold.lock().unwrap() = true;
    session.submit(TEXT_ONE.into(), 1).unwrap();
    assert!(wait_until(|| inbox.revisions() == vec![1]));
    session.submit(TEXT_TWO.into(), 2).unwrap();
    assert!(wait_until(|| session.counts().requests == 2));
    thread::sleep(Duration::from_millis(50));
    session.submit(TEXT_ONE.into(), 3).unwrap();
    *inbox.hold.lock().unwrap() = false;
    inbox.released.notify_all();
    assert!(wait_until(|| inbox.revisions() == vec![1, 3]));
    assert_eq!(session.counts().stale_dropped, 1);
}

#[test]
fn timeout_cancels_and_reports() {
    let (session, inbox, provider) = start(500, MockBehaviour::Normal, config(50, ResendPolicy::ReRequestUnchanged, 200));
    session.submit(TEXT_ONE.into(), 1).unwrap();
    assert!(wait_until(|| inbox.revisions() == vec![1]));
    assert_eq!(inbox.results.lock().unwrap()[0].outcome, AssistOutcome::TimedOut);
    assert!(inbox.results.lock().unwrap()[0].diagnostics.is_empty());
    assert_eq!(provider.cancelled_requests().len(), 1);
    assert_eq!(session.counts().timeouts, 1);
}

#[test]
fn schema_violation_and_provider_errors_deliver_no_suggestions() {
    let (session, inbox, _) = start(0, MockBehaviour::UnknownSentenceId, config(1_000, ResendPolicy::ReRequestUnchanged, 200));
    session.submit(TEXT_ONE.into(), 1).unwrap();
    assert!(wait_until(|| inbox.revisions() == vec![1]));
    assert_eq!(inbox.results.lock().unwrap()[0].outcome, AssistOutcome::SchemaViolation);
    assert!(inbox.results.lock().unwrap()[0].diagnostics.is_empty());

    let (session, inbox, _) = start(0, MockBehaviour::Fail(ProviderError::Refused), config(1_000, ResendPolicy::ReRequestUnchanged, 200));
    session.submit(TEXT_ONE.into(), 1).unwrap();
    assert!(wait_until(|| inbox.revisions() == vec![1]));
    assert_eq!(inbox.results.lock().unwrap()[0].outcome, AssistOutcome::ProviderFailed { error: ProviderError::Refused });
}

#[test]
fn daily_request_cap_pauses_visibly() {
    let (session, inbox, _) = start(0, MockBehaviour::Normal, config(1_000, ResendPolicy::ReRequestUnchanged, 1));
    session.submit(TEXT_ONE.into(), 1).unwrap();
    assert!(wait_until(|| inbox.revisions() == vec![1]));
    session.submit(TEXT_TWO.into(), 2).unwrap();
    assert!(wait_until(|| inbox.revisions() == vec![1, 2]));
    assert_eq!(inbox.results.lock().unwrap()[1].outcome, AssistOutcome::Paused { reason: PauseReason::DailyRequestCap });
    assert_eq!(session.budget_usage().paused, Some(PauseReason::DailyRequestCap));
    assert_eq!(session.counts().requests, 1);
}

#[test]
fn strict_drop_sends_only_changed_sentences_and_rerequest_sends_all() {
    for (policy, expected) in [(ResendPolicy::StrictDrop, 1), (ResendPolicy::ReRequestUnchanged, 3)] {
        let (session, inbox, _) = start(0, MockBehaviour::Normal, config(1_000, policy, 200));
        session.submit(TEXT_ONE.into(), 1).unwrap();
        assert!(wait_until(|| inbox.revisions() == vec![1]));
        session.submit(TEXT_TWO.into(), 2).unwrap();
        assert!(wait_until(|| inbox.revisions() == vec![1, 2]));
        assert_eq!(inbox.results.lock().unwrap()[1].sentences_sent, expected, "{policy:?}");
    }
}

#[test]
fn request_ids_are_unique_across_sessions_sharing_a_provider() {
    let provider = Arc::new(DeterministicMockProvider::new(0, MockBehaviour::Normal));
    let mut ids = Vec::new();
    for _ in 0..2 {
        let inbox = Arc::new(Inbox::default());
        let session = AssistSession::new(provider.clone(), inbox.clone(), config(1_000, ResendPolicy::ReRequestUnchanged, 200));
        session.submit(TEXT_ONE.into(), 1).unwrap();
        assert!(wait_until(|| inbox.revisions() == vec![1]));
        ids.push(inbox.results.lock().unwrap()[0].correlation.request_id);
    }
    assert_ne!(ids[0], ids[1]);
}

#[test]
fn incomplete_trailing_sentence_is_not_sent() {
    let (session, inbox, _) = start(0, MockBehaviour::Normal, config(1_000, ResendPolicy::ReRequestUnchanged, 200));
    session.submit("Done here. Still typing this".into(), 1).unwrap();
    assert!(wait_until(|| inbox.revisions() == vec![1]));
    assert_eq!(inbox.results.lock().unwrap()[0].sentences_sent, 1);
}

/// Answers from a script, one per call, and keeps the instructions each call received.
struct ScriptedProvider {
    answers: Mutex<Vec<Result<Vec<AssistItem>, ProviderError>>>,
    instructions: Mutex<Vec<String>>,
}

impl ScriptedProvider {
    fn new(answers: Vec<Result<Vec<AssistItem>, ProviderError>>) -> Arc<Self> {
        Arc::new(Self { answers: Mutex::new(answers), instructions: Mutex::new(Vec::new()) })
    }
}

impl AssistProvider for ScriptedProvider {
    fn provider_id(&self) -> String {
        "scripted".into()
    }
    fn generate(&self, request: AssistRequest) -> Result<AssistResponse, ProviderError> {
        self.instructions.lock().unwrap().push(request.instructions);
        let answer = self.answers.lock().unwrap().remove(0)?;
        Ok(AssistResponse { model: "scripted-1".into(), items: answer, input_tokens: Some(10), output_tokens: Some(5) })
    }
    fn cancel(&self, _request_id: u64) {}
}

fn rewrite(sentence_id: u32, text: &str) -> AssistItem {
    AssistItem { sentence_id, rewrite: Some(text.into()), category: "clarity".into() }
}

fn run_scripted(answers: Vec<Result<Vec<AssistItem>, ProviderError>>, daily_request_cap: u32)
    -> (AssistResult, Arc<ScriptedProvider>, Arc<AssistSession>) {
    let provider = ScriptedProvider::new(answers);
    let inbox = Arc::new(Inbox::default());
    let session = AssistSession::new(provider.clone(), inbox.clone(), config(1_000, ResendPolicy::ReRequestUnchanged, daily_request_cap));
    session.submit(TEXT_ONE.into(), 1).unwrap();
    assert!(wait_until(|| inbox.revisions() == vec![1]));
    let result = inbox.results.lock().unwrap()[0].clone();
    (result, provider, session)
}

#[test]
fn repeated_sentence_id_is_repaired_once_with_a_text_free_reason() {
    let repeated = vec![rewrite(0, "First sentence here."), rewrite(0, "First one here.")];
    let (result, provider, session) = run_scripted(vec![Ok(repeated), Ok(vec![rewrite(0, "First sentence here.")])], 200);
    assert_eq!(result.outcome, AssistOutcome::Completed);
    assert!(result.repair_attempted);
    assert_eq!(result.diagnostics.len(), 1);
    assert_eq!((result.input_tokens, result.output_tokens), (20, 10), "both attempts are charged");
    let instructions = provider.instructions.lock().unwrap().clone();
    assert_eq!(instructions.len(), 2);
    assert!(instructions[1].contains("same sentence id more than once") && instructions[1].contains("from 0 to 2"));
    for sentence in ["First sentence is here.", "Second one, longer here.", "Third: 42 items."] {
        assert!(!instructions[1].contains(sentence), "the repair reason carries no user text");
    }
    let counts = session.counts();
    assert_eq!((counts.requests, counts.repairs, counts.schema_violations), (2, 1, 0));
    assert_eq!(session.budget_usage().requests_today, 2, "the repair counts against the daily cap");
}

#[test]
fn a_second_structure_violation_is_not_repaired_again() {
    let bad = || Ok(vec![rewrite(7, "Out of range.")]);
    let (result, provider, session) = run_scripted(vec![bad(), bad(), bad()], 200);
    assert_eq!(result.outcome, AssistOutcome::SchemaViolation);
    assert!(result.repair_attempted && result.diagnostics.is_empty());
    assert_eq!(provider.instructions.lock().unwrap().len(), 2);
    assert!(provider.instructions.lock().unwrap()[1].contains("sentence id that was not in the input"));
    assert_eq!((session.counts().requests, session.counts().repairs, session.counts().schema_violations), (2, 1, 1));
}

#[test]
fn a_provider_reported_schema_violation_is_repaired() {
    let (result, provider, _session) =
        run_scripted(vec![Err(ProviderError::SchemaViolation), Ok(vec![rewrite(1, "Second one, longer.")])], 200);
    assert_eq!(result.outcome, AssistOutcome::Completed);
    assert!(result.repair_attempted && result.diagnostics.len() == 1);
    assert!(provider.instructions.lock().unwrap()[1].contains("did not match the required format"));
}

#[test]
fn no_repair_when_the_daily_request_cap_is_reached() {
    let (result, provider, session) = run_scripted(vec![Err(ProviderError::SchemaViolation), Ok(vec![])], 1);
    assert_eq!(result.outcome, AssistOutcome::SchemaViolation);
    assert!(!result.repair_attempted);
    assert_eq!(provider.instructions.lock().unwrap().len(), 1);
    assert_eq!((session.counts().requests, session.counts().repairs), (1, 0));
}

#[test]
fn other_provider_errors_are_not_repaired() {
    let (result, provider, _session) = run_scripted(vec![Err(ProviderError::Refused), Ok(vec![])], 200);
    assert_eq!(result.outcome, AssistOutcome::ProviderFailed { error: ProviderError::Refused });
    assert_eq!(provider.instructions.lock().unwrap().len(), 1);
}

fn messaging(debounce_ms: u32) -> AssistConfig {
    AssistConfig { debounce_ms, complete_on_idle: true, ..config(1_000, ResendPolicy::ReRequestUnchanged, 200) }
}

#[test]
fn an_idle_messaging_composer_sends_the_unpunctuated_message() {
    let (session, inbox, _) = start(0, MockBehaviour::Normal, messaging(50));
    session.submit("hey can u review my pr when u get a sec".into(), 1).unwrap();
    assert!(wait_until(|| inbox.revisions() == vec![1]));
    assert_eq!(inbox.results.lock().unwrap()[0].sentences_sent, 1);
}

#[test]
fn without_messaging_mode_an_unpunctuated_message_is_never_sent() {
    let (session, inbox, _) = start(0, MockBehaviour::Normal, config(1_000, ResendPolicy::ReRequestUnchanged, 200));
    session.submit("hey can u review my pr when u get a sec".into(), 1).unwrap();
    assert!(wait_until(|| inbox.revisions() == vec![1]));
    assert_eq!(inbox.results.lock().unwrap()[0].outcome, AssistOutcome::NothingToSend);
}

#[test]
fn typing_within_the_idle_window_sends_nothing_until_the_pause() {
    let (session, inbox, _) = start(0, MockBehaviour::Normal, messaging(150));
    for (revision, text) in ["hey", "hey can", "hey can u", "hey can u review"].iter().enumerate() {
        session.submit((*text).into(), revision as u64 + 1).unwrap();
        thread::sleep(Duration::from_millis(40));
    }
    assert!(wait_until(|| inbox.revisions() == vec![4]));
    assert_eq!(session.counts().requests, 1, "one request, after the pause, for the last revision only");
}

#[test]
fn send_clears_the_composer_and_the_pending_result_is_never_delivered() {
    let (session, inbox, _) = start(300, MockBehaviour::Normal, messaging(20));
    session.submit("We was late again".into(), 1).unwrap();
    thread::sleep(Duration::from_millis(80));
    session.submit(String::new(), 2).unwrap();
    assert!(wait_until(|| inbox.revisions() == vec![2]));
    thread::sleep(Duration::from_millis(400));
    let results = inbox.results.lock().unwrap();
    assert_eq!(results.iter().map(|result| result.revision).collect::<Vec<_>>(), vec![2]);
    assert!(results[0].diagnostics.is_empty());
}

#[test]
fn a_technical_profile_field_never_reaches_the_provider() {
    let technical = AssistConfig { technical_profile: true, ..config(1_000, ResendPolicy::ReRequestUnchanged, 200) };
    let (session, inbox, provider) = start(0, MockBehaviour::Normal, technical);
    session.submit(TEXT_ONE.into(), 1).unwrap();
    assert!(wait_until(|| inbox.revisions() == vec![1]));
    let result = inbox.results.lock().unwrap()[0].clone();
    assert_eq!(result.outcome, AssistOutcome::OffInTechnicalProfile);
    assert!(result.diagnostics.is_empty() && result.sentences_sent == 0);
    assert_eq!((session.counts().requests, provider.cancelled_requests().len()), (0, 0));
}
