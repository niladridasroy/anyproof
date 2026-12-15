//! Budgets with per-sentence sending: an editing session sends each new sentence once, a token budget smaller
//! than the session needs pauses it visibly, and cancelled requests count against the request cap and token budget.

use std::collections::HashSet;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};
use wa_core::assist_budget::AssistBudget;
use wa_core::assist_contract::*;
use wa_core::assist_fixtures::stale_comparison_scripts;
use wa_core::assist_mock_provider::{DeterministicMockProvider, MockBehaviour};
use wa_core::assist_replay::replay_script;
use wa_core::assist_session::{AssistConfig, AssistListener, AssistSession};
use wa_core::sentence_segmenter::segment_sentences;

const MOCK_LATENCY_MS: u64 = 150;
const SHORT_PAUSE_MS: u32 = 30;
const SETTLE_WAIT_MS: u32 = 3_000;
const UNLIMITED_TOKENS: u32 = 1_000_000;

fn config(daily_request_cap: u32, daily_token_budget: u32) -> AssistConfig {
    AssistConfig {
        field_id: "budget-field".into(),
        task: AssistTask::SentenceSuggest,
        timeout_ms: 5_000,
        debounce_ms: 0,
        budget: AssistBudget { daily_request_cap, max_input_chars: 2_000, max_output_tokens: 512, daily_token_budget },
        complete_on_idle: false,
        technical_profile: false,
        english_variant: None,
        retry_after_ms: 10_000,
    }
}

#[derive(Default)]
struct Inbox(Mutex<Vec<AssistResult>>);

impl AssistListener for Inbox {
    fn on_assist_result(&self, result: AssistResult) {
        self.0.lock().unwrap().push(result);
    }
}

fn wait_until(condition: impl Fn() -> bool) -> bool {
    let deadline = Instant::now() + Duration::from_secs(5);
    while !condition() && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(2));
    }
    condition()
}

#[test]
fn an_editing_session_sends_each_new_sentence_once_and_a_smaller_token_budget_pauses_it() {
    for script in stale_comparison_scripts(SHORT_PAUSE_MS) {
        let distinct: HashSet<String> = script
            .steps
            .iter()
            .flat_map(|step| segment_sentences(&step.text))
            .filter(|sentence| sentence.complete)
            .map(|sentence| sentence.text)
            .collect();
        let provider = Arc::new(DeterministicMockProvider::new(MOCK_LATENCY_MS, MockBehaviour::Normal));
        let inbox = Arc::new(Inbox::default());
        let session = AssistSession::new(provider, inbox.clone(), config(200, UNLIMITED_TOKENS));
        for (index, step) in script.steps.iter().enumerate() {
            session.submit(step.text.clone(), index as u64 + 1).unwrap();
            thread::sleep(Duration::from_millis(u64::from(step.pause_ms)));
        }
        let last = script.steps.len() as u64;
        assert!(wait_until(|| inbox.0.lock().unwrap().iter().any(|result| result.revision == last && result.waiting_sentences == 0)));
        let counts = session.counts();
        assert_eq!(counts.sentences_sent, distinct.len() as u64, "{}: every new sentence is sent once", script.session_id);

        let budget = (counts.tokens / 2) as u32;
        let provider = Arc::new(DeterministicMockProvider::new(MOCK_LATENCY_MS, MockBehaviour::Normal));
        let steps = replay_script(provider, config(200, budget), script.clone(), SETTLE_WAIT_MS);
        assert!(steps.iter().any(|step| step.outcome.contains("DailyTokenBudget")), "{}: budget {budget} pauses", script.session_id);
    }
}

#[test]
fn a_cancelled_request_counts_against_the_cap_and_the_token_budget() {
    let provider = Arc::new(DeterministicMockProvider::new(400, MockBehaviour::Normal));
    let inbox = Arc::new(Inbox::default());
    let session = AssistSession::new(provider, inbox.clone(), config(2, UNLIMITED_TOKENS));
    session.submit("First sentence is here.".into(), 1).unwrap();
    assert!(wait_until(|| session.counts().requests == 1));
    session.submit("Another sentence entirely.".into(), 2).unwrap();
    let from_a_request = |revision: u64| {
        let inbox = inbox.clone();
        move || inbox.0.lock().unwrap().iter().find(|result| result.revision == revision && result.correlation.request_id != 0).cloned()
    };
    assert!(wait_until(|| from_a_request(2)().is_some()));
    let completed = from_a_request(2)().unwrap();
    assert_eq!(completed.outcome, AssistOutcome::Completed);
    assert_eq!(session.counts().cancelled, 1);
    let usage = session.budget_usage();
    assert_eq!(usage.requests_today, 2, "the cancelled request is charged");
    assert!(usage.tokens_today > completed.input_tokens + completed.output_tokens, "its input tokens are charged too");

    session.submit("Another sentence entirely. A third one.".into(), 3).unwrap();
    assert!(wait_until(|| from_a_request(3)().is_some()));
    assert_eq!(from_a_request(3)().unwrap().outcome, AssistOutcome::Paused { reason: PauseReason::DailyRequestCap });
}
