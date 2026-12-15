//! AssistSession contract: correlation and source on every result, a result at once from cached answers, finished
//! sentences sent without waiting, cancellation only when a request's sentences are gone, late results ignored,
//! stale results dropped at delivery, timeouts, schema violations and repair, budgets, failure backoff.

use std::sync::{Arc, Condvar, Mutex};
use std::thread;
use std::time::{Duration, Instant};
use wa_core::assist_budget::AssistBudget;
use wa_core::assist_contract::*;
use wa_core::assist_mock_provider::{DeterministicMockProvider, MockBehaviour};
use wa_core::assist_session::{AssistConfig, AssistListener, AssistSession};
use wa_core::utf16_mapping::utf16_substring;

const TEXT_ONE: &str = "First sentence is here. Second one, longer here. Third: 42 items.";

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

fn config(timeout_ms: u32, daily_request_cap: u32) -> AssistConfig {
    AssistConfig {
        field_id: "field-1".into(),
        task: AssistTask::SentenceSuggest,
        timeout_ms,
        debounce_ms: 0,
        budget: AssistBudget { daily_request_cap, max_input_chars: 2_000, max_output_tokens: 200, daily_token_budget: 100_000 },
        complete_on_idle: false,
        technical_profile: false,
        english_variant: None,
        retry_after_ms: 10_000,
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

/// The first delivered result that matches.
fn wait_for(inbox: &Inbox, matches: impl Fn(&AssistResult) -> bool) -> AssistResult {
    assert!(wait_until(|| inbox.results.lock().unwrap().iter().any(&matches)), "no matching result was delivered");
    inbox.results.lock().unwrap().iter().find(|result| matches(result)).unwrap().clone()
}

/// A result delivered when a request finished, rather than at a submit.
fn from_a_request(result: &AssistResult) -> bool {
    result.correlation.request_id != 0
}

#[test]
fn delivers_whole_sentence_diagnostics_with_correlation_and_source() {
    let (session, inbox, _) = start(0, MockBehaviour::Normal, config(1_000, 200));
    session.submit(TEXT_ONE.into(), 1).unwrap();
    let result = wait_for(&inbox, from_a_request);
    assert_eq!((result.correlation.field_id.as_str(), result.correlation.revision, result.revision), ("field-1", 1, 1));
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
    assert_eq!(session.counts().requests, 1);
}

#[test]
fn a_submit_delivers_cached_answers_at_once_without_a_request() {
    let (session, inbox, _) = start(0, MockBehaviour::Normal, config(1_000, 200));
    session.submit(TEXT_ONE.into(), 1).unwrap();
    let answered = wait_for(&inbox, from_a_request);
    session.submit(TEXT_ONE.into(), 2).unwrap();
    let cached = wait_for(&inbox, |result| result.revision == 2);
    assert_eq!(cached.correlation.request_id, 0);
    assert_eq!(cached.outcome, AssistOutcome::Completed);
    assert!(!cached.diagnostics.is_empty());
    assert_eq!(cached.diagnostics, answered.diagnostics);
    assert_eq!((cached.sentences_reused, cached.waiting_sentences), (3, 0));
    assert_eq!(session.counts().requests, 1);
}

/// Answers from a script, one per call (an empty answer once the script runs out), and keeps every request.
struct ScriptedProvider {
    answers: Mutex<Vec<Result<Vec<AssistItem>, ProviderError>>>,
    requests: Mutex<Vec<AssistRequest>>,
}

impl ScriptedProvider {
    fn new(answers: Vec<Result<Vec<AssistItem>, ProviderError>>) -> Arc<Self> {
        Arc::new(Self { answers: Mutex::new(answers), requests: Mutex::new(Vec::new()) })
    }

    fn instructions(&self) -> Vec<String> {
        self.requests.lock().unwrap().iter().map(|request| request.instructions.clone()).collect()
    }
}

impl AssistProvider for ScriptedProvider {
    fn provider_id(&self) -> String {
        "scripted".into()
    }
    fn generate(&self, request: AssistRequest) -> Result<AssistResponse, ProviderError> {
        self.requests.lock().unwrap().push(request);
        let mut answers = self.answers.lock().unwrap();
        let answer = if answers.is_empty() { Ok(Vec::new()) } else { answers.remove(0) }?;
        Ok(AssistResponse { model: "scripted-1".into(), items: answer, input_tokens: Some(10), output_tokens: Some(5) })
    }
    fn cancel(&self, _request_id: u64) {}
}

fn rewrite(sentence_id: u32, text: &str) -> AssistItem {
    AssistItem { sentence_id, rewrite: Some(text.into()), category: "clarity".into() }
}

fn messaging(debounce_ms: u32) -> AssistConfig {
    AssistConfig { debounce_ms, complete_on_idle: true, ..config(1_000, 200) }
}

#[test]
fn a_finished_sentence_is_sent_without_waiting_for_the_debounce() {
    let provider = ScriptedProvider::new(Vec::new());
    let inbox = Arc::new(Inbox::default());
    let session = AssistSession::new(provider.clone(), inbox.clone(), messaging(2_000));
    let started = Instant::now();
    session.submit("We was happy. And".into(), 1).unwrap();
    assert!(wait_until(|| !provider.requests.lock().unwrap().is_empty()));
    assert!(started.elapsed() < Duration::from_millis(500), "sent after {:?}", started.elapsed());
    let sentences = provider.requests.lock().unwrap()[0].sentences.clone();
    let checked: Vec<&str> = sentences.iter().filter(|sentence| !sentence.is_context).map(|sentence| sentence.text.as_str()).collect();
    assert_eq!(checked, ["We was happy."]);
}

#[test]
fn typing_in_another_sentence_does_not_cancel_its_request() {
    let (session, inbox, provider) = start(300, MockBehaviour::Normal, config(5_000, 200));
    session.submit("First sentence is here.".into(), 1).unwrap();
    assert!(wait_until(|| session.counts().requests == 1));
    session.submit("First sentence is here. Second".into(), 2).unwrap();
    session.submit("First sentence is here. Second one is here.".into(), 3).unwrap();
    let result = wait_for(&inbox, |result| result.revision == 3 && result.waiting_sentences == 0);
    assert_eq!(result.answered.len(), 2);
    assert!(provider.cancelled_requests().is_empty());
    assert_eq!((session.counts().cancelled, session.counts().requests), (0, 2));
}

#[test]
fn an_answer_lands_on_the_latest_text_after_an_insert_before_it() {
    let (session, inbox, _) = start(300, MockBehaviour::Normal, config(5_000, 200));
    session.submit("We was happy.".into(), 1).unwrap();
    assert!(wait_until(|| session.counts().requests == 1));
    session.submit("Hi. We was happy.".into(), 2).unwrap();
    let result = wait_for(&inbox, |result| result.revision == 2 && !result.diagnostics.is_empty());
    let diagnostic = &result.diagnostics[0];
    assert_eq!((diagnostic.utf16_start, diagnostic.utf16_end), (4, 17));
    assert_eq!(diagnostic.original, "We was happy.");
}

#[test]
fn a_failed_sentence_is_not_resent_before_the_backoff_and_the_failure_is_delivered() {
    let backoff = AssistConfig { retry_after_ms: 300, ..config(1_000, 200) };
    let (session, inbox, _) = start(0, MockBehaviour::Fail(ProviderError::CredentialUnavailable), backoff);
    session.submit("We was happy.".into(), 1).unwrap();
    let failed = wait_for(&inbox, from_a_request);
    assert_eq!(failed.outcome, AssistOutcome::ProviderFailed { error: ProviderError::CredentialUnavailable });
    assert_eq!(failed.waiting_sentences, 0);
    session.submit("We was happy. And".into(), 2).unwrap();
    thread::sleep(Duration::from_millis(50));
    assert_eq!(session.counts().requests, 1, "not resent within the backoff");
    thread::sleep(Duration::from_millis(300));
    session.submit("We was happy. And so".into(), 3).unwrap();
    assert!(wait_until(|| session.counts().requests == 2), "resent once the backoff has passed");
}

#[test]
fn context_lines_are_sent_but_never_answered() {
    let provider = ScriptedProvider::new(vec![
        Ok(Vec::new()),
        Ok(vec![rewrite(1, "First sentence here.")]),
        Ok(vec![rewrite(0, "Second one, longer.")]),
    ]);
    let inbox = Arc::new(Inbox::default());
    let session = AssistSession::new(provider.clone(), inbox.clone(), config(1_000, 200));
    session.submit("First sentence is here.".into(), 1).unwrap();
    wait_for(&inbox, from_a_request);
    session.submit("First sentence is here. Second one, longer here.".into(), 2).unwrap();
    let result = wait_for(&inbox, |result| result.revision == 2 && from_a_request(result));
    let requests = provider.requests.lock().unwrap().clone();
    assert_eq!(requests.len(), 3);
    let lines: Vec<(&str, bool)> = requests[1].sentences.iter().map(|sentence| (sentence.text.as_str(), sentence.is_context)).collect();
    assert_eq!(lines, [("First sentence is here.", true), ("Second one, longer here.", false)]);
    assert_eq!(requests[1].sentences[1].sentence_id, 0);
    assert!(provider.instructions()[2].contains("sentence id that was not in the input"));
    assert!(result.repair_attempted);
    assert_eq!(result.diagnostics.len(), 1);
    assert_eq!(result.diagnostics[0].original, "Second one, longer here.");
}

#[test]
fn the_result_reports_answered_spans_and_waiting_sentences() {
    let (session, inbox, _) = start(200, MockBehaviour::Normal, config(5_000, 200));
    session.submit("We was happy.".into(), 1).unwrap();
    let waiting = wait_for(&inbox, |result| result.revision == 1);
    assert_eq!((waiting.waiting_sentences, waiting.sentences_reused, waiting.answered.len()), (1, 0, 0));
    let answered = wait_for(&inbox, from_a_request);
    assert_eq!(answered.answered, [AnsweredSpan { utf16_start: 0, utf16_end: 13 }]);
    assert_eq!(answered.waiting_sentences, 0);
    session.submit("We was happy. They was sad.".into(), 2).unwrap();
    let next = wait_for(&inbox, |result| result.revision == 2);
    assert_eq!(next.answered, [AnsweredSpan { utf16_start: 0, utf16_end: 13 }]);
    assert_eq!((next.waiting_sentences, next.sentences_reused), (1, 1));
}

#[test]
fn a_request_result_counts_only_earlier_answers_as_reused_and_names_its_revision() {
    let (session, inbox, _) = start(0, MockBehaviour::Normal, config(1_000, 200));
    session.submit("We was happy.".into(), 1).unwrap();
    let first = wait_for(&inbox, from_a_request);
    assert_eq!(first.sentences_reused, 0);
    session.submit("We was happy. They was sad.".into(), 2).unwrap();
    let second = wait_for(&inbox, |result| result.revision == 2 && from_a_request(result));
    assert_eq!(second.sentences_reused, 1);
    assert_eq!((first.sent_for_revision, second.sent_for_revision), (1, 2));
    assert_eq!(wait_for(&inbox, |result| result.revision == 2 && !from_a_request(result)).sent_for_revision, 0);
}

#[test]
fn late_result_after_cancel_is_ignored() {
    let (session, inbox, provider) = start(200, MockBehaviour::IgnoreCancel, config(5_000, 200));
    session.submit(TEXT_ONE.into(), 1).unwrap();
    assert!(wait_until(|| session.counts().requests == 1));
    session.submit(String::new(), 2).unwrap();
    assert!(wait_until(|| session.counts().late_ignored == 1));
    assert_eq!((session.counts().cancelled, provider.cancelled_requests().len()), (1, 1));
    assert!(inbox.results.lock().unwrap().iter().all(|result| !from_a_request(result)), "a cancelled request delivers nothing");
}

#[test]
fn result_queued_behind_a_newer_revision_is_dropped_as_stale() {
    let (session, inbox, _) = start(0, MockBehaviour::Normal, config(1_000, 200));
    *inbox.hold.lock().unwrap() = true;
    session.submit(TEXT_ONE.into(), 1).unwrap();
    assert!(wait_until(|| inbox.revisions() == vec![1]));
    assert!(wait_until(|| session.counts().requests == 1));
    thread::sleep(Duration::from_millis(50));
    session.submit(TEXT_ONE.into(), 2).unwrap();
    *inbox.hold.lock().unwrap() = false;
    inbox.released.notify_all();
    assert!(wait_until(|| inbox.revisions() == vec![1, 2]));
    assert_eq!(session.counts().stale_dropped, 1);
}

#[test]
fn timeout_cancels_and_reports() {
    let (session, inbox, provider) = start(500, MockBehaviour::Normal, config(50, 200));
    session.submit(TEXT_ONE.into(), 1).unwrap();
    let result = wait_for(&inbox, from_a_request);
    assert_eq!(result.outcome, AssistOutcome::TimedOut);
    assert!(result.diagnostics.is_empty());
    assert_eq!(provider.cancelled_requests().len(), 1);
    assert_eq!(session.counts().timeouts, 1);
}

#[test]
fn schema_violation_and_provider_errors_deliver_no_suggestions() {
    let (session, inbox, _) = start(0, MockBehaviour::UnknownSentenceId, config(1_000, 200));
    session.submit(TEXT_ONE.into(), 1).unwrap();
    let result = wait_for(&inbox, from_a_request);
    assert_eq!(result.outcome, AssistOutcome::SchemaViolation);
    assert!(result.diagnostics.is_empty());
    drop(session);

    let (session, inbox, _) = start(0, MockBehaviour::Fail(ProviderError::Refused), config(1_000, 200));
    session.submit(TEXT_ONE.into(), 1).unwrap();
    assert_eq!(wait_for(&inbox, from_a_request).outcome, AssistOutcome::ProviderFailed { error: ProviderError::Refused });
}

#[test]
fn daily_request_cap_pauses_visibly() {
    let (session, inbox, _) = start(0, MockBehaviour::Normal, config(1_000, 1));
    session.submit(TEXT_ONE.into(), 1).unwrap();
    wait_for(&inbox, from_a_request);
    session.submit(format!("{TEXT_ONE} A new sentence."), 2).unwrap();
    let paused = wait_for(&inbox, |result| result.revision == 2 && from_a_request(result));
    assert_eq!(paused.outcome, AssistOutcome::Paused { reason: PauseReason::DailyRequestCap });
    assert_eq!(session.budget_usage().paused, Some(PauseReason::DailyRequestCap));
    assert_eq!(session.counts().requests, 1);
}

#[test]
fn request_ids_are_unique_across_sessions_sharing_a_provider() {
    let provider = Arc::new(DeterministicMockProvider::new(0, MockBehaviour::Normal));
    let mut ids = Vec::new();
    for _ in 0..2 {
        let inbox = Arc::new(Inbox::default());
        let session = AssistSession::new(provider.clone(), inbox.clone(), config(1_000, 200));
        session.submit(TEXT_ONE.into(), 1).unwrap();
        ids.push(wait_for(&inbox, from_a_request).correlation.request_id);
    }
    assert_ne!(ids[0], ids[1]);
}

#[test]
fn incomplete_trailing_sentence_is_not_sent() {
    let (session, inbox, _) = start(0, MockBehaviour::Normal, config(1_000, 200));
    session.submit("Done here. Still typing this".into(), 1).unwrap();
    assert_eq!(wait_for(&inbox, from_a_request).sentences_sent, 1);
}

fn run_scripted(answers: Vec<Result<Vec<AssistItem>, ProviderError>>, daily_request_cap: u32)
    -> (AssistResult, Arc<ScriptedProvider>, Arc<AssistSession>) {
    let provider = ScriptedProvider::new(answers);
    let inbox = Arc::new(Inbox::default());
    let session = AssistSession::new(provider.clone(), inbox.clone(), config(1_000, daily_request_cap));
    session.submit(TEXT_ONE.into(), 1).unwrap();
    let result = wait_for(&inbox, from_a_request);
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
    let instructions = provider.instructions();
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
    assert_eq!(provider.instructions().len(), 2);
    assert!(provider.instructions()[1].contains("sentence id that was not in the input"));
    assert_eq!((session.counts().requests, session.counts().repairs, session.counts().schema_violations), (2, 1, 1));
}

#[test]
fn a_provider_reported_schema_violation_is_repaired() {
    let (result, provider, _session) =
        run_scripted(vec![Err(ProviderError::SchemaViolation), Ok(vec![rewrite(1, "Second one, longer.")])], 200);
    assert_eq!(result.outcome, AssistOutcome::Completed);
    assert!(result.repair_attempted && result.diagnostics.len() == 1);
    assert!(provider.instructions()[1].contains("did not match the required format"));
}

#[test]
fn no_repair_when_the_daily_request_cap_is_reached() {
    let (result, provider, session) = run_scripted(vec![Err(ProviderError::SchemaViolation), Ok(vec![])], 1);
    assert_eq!(result.outcome, AssistOutcome::SchemaViolation);
    assert!(!result.repair_attempted);
    assert_eq!(provider.instructions().len(), 1);
    assert_eq!((session.counts().requests, session.counts().repairs), (1, 0));
}

#[test]
fn other_provider_errors_are_not_repaired() {
    let (result, provider, _session) = run_scripted(vec![Err(ProviderError::Refused), Ok(vec![])], 200);
    assert_eq!(result.outcome, AssistOutcome::ProviderFailed { error: ProviderError::Refused });
    assert_eq!(provider.instructions().len(), 1);
}

#[test]
fn an_idle_messaging_composer_sends_the_unpunctuated_message() {
    let (session, inbox, _) = start(0, MockBehaviour::Normal, messaging(50));
    session.submit("hey can u review my pr when u get a sec".into(), 1).unwrap();
    assert_eq!(wait_for(&inbox, from_a_request).sentences_sent, 1);
}

#[test]
fn without_messaging_mode_an_unpunctuated_message_is_never_sent() {
    let (session, inbox, _) = start(0, MockBehaviour::Normal, config(1_000, 200));
    session.submit("hey can u review my pr when u get a sec".into(), 1).unwrap();
    assert_eq!(wait_for(&inbox, |result| result.revision == 1).outcome, AssistOutcome::NothingToSend);
    thread::sleep(Duration::from_millis(50));
    assert_eq!(session.counts().requests, 0);
}

#[test]
fn typing_within_the_idle_window_sends_nothing_until_the_pause() {
    let (session, inbox, _) = start(0, MockBehaviour::Normal, messaging(150));
    for (revision, text) in ["hey", "hey can", "hey can u", "hey can u review"].iter().enumerate() {
        session.submit((*text).into(), revision as u64 + 1).unwrap();
        thread::sleep(Duration::from_millis(40));
    }
    assert_eq!(session.counts().requests, 0, "nothing is sent while typing");
    let result = wait_for(&inbox, from_a_request);
    assert_eq!(result.revision, 4);
    assert_eq!(session.counts().requests, 1, "one request, after the pause, for the last revision only");
}

#[test]
fn send_clears_the_composer_and_the_pending_result_is_never_delivered() {
    let (session, inbox, _) = start(300, MockBehaviour::Normal, messaging(20));
    session.submit("We was late again".into(), 1).unwrap();
    assert!(wait_until(|| session.counts().requests == 1));
    session.submit(String::new(), 2).unwrap();
    assert!(wait_until(|| inbox.revisions().last() == Some(&2)));
    thread::sleep(Duration::from_millis(400));
    let results = inbox.results.lock().unwrap();
    assert!(results.iter().all(|result| result.diagnostics.is_empty() && !from_a_request(result)));
    assert_eq!(results.last().unwrap().revision, 2);
    assert_eq!(session.counts().cancelled, 1);
}

#[test]
fn a_non_messaging_field_sends_an_edited_sentence_after_the_idle_delay() {
    let document = AssistConfig { debounce_ms: 200, ..config(1_000, 200) };
    let (session, inbox, _) = start(0, MockBehaviour::Normal, document);
    session.submit("Start here. End here.".into(), 1).unwrap();
    wait_for(&inbox, from_a_request);
    let edited = Instant::now();
    session.submit("Start herx. End here.".into(), 2).unwrap();
    session.submit("Start herxy. End here.".into(), 3).unwrap();
    thread::sleep(Duration::from_millis(80));
    assert_eq!(session.counts().requests, 1, "nothing is sent while the sentence is edited");
    assert!(wait_until(|| session.counts().requests == 2), "sent after the pause");
    assert!(edited.elapsed() >= Duration::from_millis(200), "sent after {:?}", edited.elapsed());
    assert_eq!(session.counts().requests, 2, "one request, for the last revision only");
}

#[test]
fn a_technical_profile_field_never_reaches_the_provider() {
    let technical = AssistConfig { technical_profile: true, ..config(1_000, 200) };
    let (session, inbox, provider) = start(0, MockBehaviour::Normal, technical);
    session.submit(TEXT_ONE.into(), 1).unwrap();
    assert!(wait_until(|| inbox.revisions() == vec![1]));
    let result = inbox.results.lock().unwrap()[0].clone();
    assert_eq!(result.outcome, AssistOutcome::OffInTechnicalProfile);
    assert!(result.diagnostics.is_empty() && result.sentences_sent == 0);
    assert_eq!((session.counts().requests, provider.cancelled_requests().len()), (0, 0));
}
