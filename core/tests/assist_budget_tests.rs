//! Budgets under the re-request policy: its extra token cost against strict drop, a token budget that strict drop
//! fits but re-request exhausts, and cancelled requests charged against the request cap and the token budget.

use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};
use wa_core::assist_budget::AssistBudget;
use wa_core::assist_contract::*;
use wa_core::assist_fixtures::stale_comparison_scripts;
use wa_core::assist_mock_provider::{DeterministicMockProvider, MockBehaviour};
use wa_core::assist_replay::{replay_script, StepMeasurement};
use wa_core::assist_session::{AssistConfig, AssistListener, AssistSession, ResendPolicy};

const MOCK_LATENCY_MS: u64 = 150;
const SHORT_PAUSE_MS: u32 = 30;
const SETTLE_WAIT_MS: u32 = 3_000;
const UNLIMITED_TOKENS: u32 = 1_000_000;

fn config(policy: ResendPolicy, daily_request_cap: u32, daily_token_budget: u32) -> AssistConfig {
    AssistConfig {
        field_id: "budget-field".into(),
        task: AssistTask::SentenceSuggest,
        timeout_ms: 5_000,
        debounce_ms: 0,
        resend_policy: policy,
        budget: AssistBudget { daily_request_cap, max_input_chars: 2_000, max_output_tokens: 512, daily_token_budget },
        complete_on_idle: false,
        technical_profile: false,
        english_variant: None,
    }
}

fn run(policy: ResendPolicy, daily_token_budget: u32) -> Vec<Vec<StepMeasurement>> {
    stale_comparison_scripts(SHORT_PAUSE_MS)
        .into_iter()
        .map(|script| {
            let provider = Arc::new(DeterministicMockProvider::new(MOCK_LATENCY_MS, MockBehaviour::Normal));
            replay_script(provider, config(policy, 200, daily_token_budget), script, SETTLE_WAIT_MS)
        })
        .collect()
}

fn total_tokens(runs: &[Vec<StepMeasurement>]) -> Vec<u64> {
    runs.iter().map(|steps| steps.last().unwrap().total_tokens).collect()
}

#[test]
fn rerequest_costs_more_tokens_and_a_budget_sized_for_strict_drop_pauses_it() {
    let strict = run(ResendPolicy::StrictDrop, UNLIMITED_TOKENS);
    let rerequest = run(ResendPolicy::ReRequestUnchanged, UNLIMITED_TOKENS);
    let (strict_tokens, rerequest_tokens) = (total_tokens(&strict), total_tokens(&rerequest));
    let ratio = rerequest_tokens.iter().sum::<u64>() as f64 / strict_tokens.iter().sum::<u64>() as f64;
    println!("strict {strict_tokens:?} rerequest {rerequest_tokens:?} ratio {ratio:.2}");
    // The instructions are sent with every request, so longer instructions narrow the ratio.
    assert!((1.2..=2.5).contains(&ratio), "re-request token ratio {ratio:.2} is outside the measured range");
    for runs in [&strict, &rerequest] {
        assert!(runs.iter().all(|steps| steps.last().unwrap().total_cancelled >= 1), "the short pause cancels a request");
    }

    for (index, tokens) in strict_tokens.iter().enumerate() {
        // Exactly what strict drop uses: the budget is checked before each request, so strict drop's last request still fits.
        let budget = *tokens as u32;
        let script = stale_comparison_scripts(SHORT_PAUSE_MS).remove(index);
        let mut outcomes = Vec::new();
        for policy in [ResendPolicy::StrictDrop, ResendPolicy::ReRequestUnchanged] {
            let provider = Arc::new(DeterministicMockProvider::new(MOCK_LATENCY_MS, MockBehaviour::Normal));
            let steps = replay_script(provider, config(policy, 200, budget), script.clone(), SETTLE_WAIT_MS);
            outcomes.push(steps.iter().any(|step| step.outcome.contains("DailyTokenBudget")));
        }
        assert_eq!(outcomes, vec![false, true], "script {index}: budget {budget} fits strict drop only");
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
fn a_cancelled_request_counts_against_the_cap_and_the_token_budget() {
    let provider = Arc::new(DeterministicMockProvider::new(400, MockBehaviour::Normal));
    let inbox = Arc::new(Inbox::default());
    let session = AssistSession::new(provider, inbox.clone(), config(ResendPolicy::ReRequestUnchanged, 2, UNLIMITED_TOKENS));
    session.submit("First sentence is here. Second one is here.".into(), 1).unwrap();
    assert!(wait_until(|| session.counts().requests == 1));
    session.submit("First sentence is here. Second one, edited.".into(), 2).unwrap();
    assert!(wait_until(|| inbox.0.lock().unwrap().len() == 1));
    let completed = inbox.0.lock().unwrap()[0].clone();
    assert_eq!((completed.revision, completed.outcome), (2, AssistOutcome::Completed));
    let usage = session.budget_usage();
    assert_eq!(usage.requests_today, 2, "the cancelled request is charged");
    assert!(usage.tokens_today > completed.input_tokens + completed.output_tokens, "its input tokens are charged too");

    session.submit("First sentence is here. Second one, edited again.".into(), 3).unwrap();
    assert!(wait_until(|| inbox.0.lock().unwrap().len() == 2));
    assert_eq!(inbox.0.lock().unwrap()[1].outcome, AssistOutcome::Paused { reason: PauseReason::DailyRequestCap });
}
