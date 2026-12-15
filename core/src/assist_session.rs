//! Automatic AI for one text field, separate from the grammar `ProofreadSession`. A `SentenceScheduler` decides
//! what goes out: each finished sentence at once, one being edited after a pause, only new or changed ones, with
//! the rest of the text as context.
//! Every submit and every finished request delivers a result for the latest revision, composed from the answers
//! so far, on one serialised delivery thread; a result whose revision is no longer current is dropped.

use crate::assist_budget::{AssistBudget, BudgetCounter, BudgetUsage};
use crate::assist_contract::*;
use crate::assist_scheduler::{Batch, Decision, SchedulerConfig, SentenceAnswer, SentenceScheduler};
use crate::english_variant::EnglishVariant;
use crate::proofread_session::SessionError;
use std::collections::HashMap;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{channel, Receiver, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use std::thread::{self, ThreadId};
use std::time::{Duration, Instant};

/// Receives results one at a time on the session's delivery thread, with no session lock held. The host must
/// still compare `result.revision` with its own current revision and run its element/content gate.
#[uniffi::export(with_foreign)]
pub trait AssistListener: Send + Sync {
    fn on_assist_result(&self, result: AssistResult);
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AssistConfig {
    pub field_id: String,
    pub task: AssistTask,
    pub timeout_ms: u32,
    /// Idle time after the last edit before a sentence being edited is sent, and in messaging composers the
    /// unfinished last sentence too.
    pub debounce_ms: u32,
    pub budget: AssistBudget,
    /// Messaging composers: after `debounce_ms` with no edit (the host resubmits on a selection change), the
    /// unfinished last fragment counts as complete, so a message without end punctuation is still checked.
    pub complete_on_idle: bool,
    /// Fields under the Technical Writing profile: automatic AI rewriting is off, nothing is sent to the
    /// provider, and every submission is answered with `OffInTechnicalProfile`. Grammar is unaffected.
    pub technical_profile: bool,
    /// The writer's English, named in every request's instructions; None leaves the instructions unchanged.
    #[uniffi(default = None)]
    pub english_variant: Option<EnglishVariant>,
    /// How long a sentence whose request failed waits before it is sent again.
    #[uniffi(default = 10_000)]
    pub retry_after_ms: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, uniffi::Record)]
pub struct AssistCounts {
    pub requests: u64,
    pub sentences_sent: u64,
    pub tokens: u64,
    pub delivered: u64,
    pub superseded: u64,
    pub stale_dropped: u64,
    pub cancelled: u64,
    pub timeouts: u64,
    pub late_ignored: u64,
    pub schema_violations: u64,
    /// Repair attempts sent after a structure violation; each also counts in `requests`.
    pub repairs: u64,
    pub provider_failures: u64,
    pub paused: u64,
    pub callback_failures: u64,
}

// More concurrent requests than this only queue up at the provider's rate limit.
const IN_FLIGHT_CAP: usize = 3;
// The on-device model runs one generation at a time, so more only compete for the same chip.
const ON_DEVICE_IN_FLIGHT_CAP: usize = 1;
const ON_DEVICE_PROVIDER_ID: &str = "apple-fm";

pub(crate) enum CallOutcome {
    Response(Result<AssistResponse, ProviderError>, u32),
    Cancelled,
}

/// A scheduled request still running; `call_id` is its current provider call (a repair gets a new one).
pub(crate) struct InFlight {
    pub(crate) call_id: u64,
    pub(crate) outcome: Sender<CallOutcome>,
}

pub(crate) struct State {
    pub(crate) latest: u64,
    // Memory only: the writer's text, so a late answer is composed onto what is on screen now.
    latest_text: String,
    pub(crate) closed: bool,
    pub(crate) counts: AssistCounts,
    pub(crate) budget: BudgetCounter,
    scheduler: SentenceScheduler,
    /// By the scheduler's request id.
    pub(crate) in_flight: HashMap<u64, InFlight>,
    results: Option<Sender<AssistResult>>,
}

pub(crate) struct Shared {
    state: Mutex<State>,
    in_callback: Mutex<()>,
    delivery_thread: OnceLock<ThreadId>,
    pub(crate) provider: Arc<dyn AssistProvider>,
    pub(crate) config: AssistConfig,
}

/// What a scheduler decision asks for, run once the state lock is released.
#[derive(Default)]
pub(crate) struct Actions {
    start: Vec<(Batch, Receiver<CallOutcome>)>,
    cancel: Vec<InFlight>,
}

#[derive(uniffi::Object)]
pub struct AssistSession {
    shared: Arc<Shared>,
    idle_jobs: Mutex<Option<Sender<u64>>>,
}

#[uniffi::export]
impl AssistSession {
    #[uniffi::constructor]
    pub fn new(provider: Arc<dyn AssistProvider>, listener: Arc<dyn AssistListener>, config: AssistConfig) -> Arc<Self> {
        let (results, result_receiver) = channel::<AssistResult>();
        let in_flight_cap = if provider.provider_id() == ON_DEVICE_PROVIDER_ID { ON_DEVICE_IN_FLIGHT_CAP } else { IN_FLIGHT_CAP };
        let scheduler = SentenceScheduler::new(
            SchedulerConfig {
                max_input_chars: config.budget.max_input_chars,
                in_flight_cap,
                retry_after: Duration::from_millis(u64::from(config.retry_after_ms)),
                complete_on_idle: config.complete_on_idle,
            },
            Box::new(|| NEXT_REQUEST_ID.fetch_add(1, Ordering::Relaxed)),
        );
        let shared = Arc::new(Shared {
            state: Mutex::new(State {
                latest: 0,
                latest_text: String::new(),
                closed: false,
                counts: AssistCounts::default(),
                budget: BudgetCounter::new(config.budget),
                scheduler,
                in_flight: HashMap::new(),
                results: Some(results),
            }),
            in_callback: Mutex::new(()),
            delivery_thread: OnceLock::new(),
            provider,
            config,
        });
        let idle_jobs = (!shared.config.technical_profile).then(|| {
            let (jobs, job_receiver) = channel::<u64>();
            let worker = Arc::clone(&shared);
            thread::spawn(move || worker.run_idle_timer(job_receiver));
            jobs
        });
        let delivery = Arc::clone(&shared);
        thread::spawn(move || {
            let _ = delivery.delivery_thread.set(thread::current().id());
            for result in result_receiver {
                let _gate = delivery.in_callback.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
                {
                    let mut state = delivery.lock();
                    if state.closed {
                        break;
                    }
                    if result.revision != state.latest {
                        state.counts.stale_dropped += 1;
                        continue;
                    }
                    state.counts.delivered += 1;
                }
                if catch_unwind(AssertUnwindSafe(|| listener.on_assist_result(result))).is_err() {
                    delivery.lock().counts.callback_failures += 1;
                }
            }
        });
        Arc::new(Self { shared, idle_jobs: Mutex::new(idle_jobs) })
    }

    /// Records `revision` as current, delivers what is already answered for it, and sends what is new.
    pub fn submit(&self, text: String, revision: u64) -> Result<(), SessionError> {
        let actions = {
            let mut state = self.shared.lock();
            if state.closed {
                return Err(SessionError::SessionClosed);
            }
            if revision <= state.latest {
                return Err(SessionError::RevisionNotNewer { submitted: revision, latest: state.latest });
            }
            state.latest = revision;
            state.latest_text = text;
            if self.shared.config.technical_profile {
                let result = self.shared.envelope(revision, 0, String::new(), AssistOutcome::OffInTechnicalProfile);
                state.deliver(result);
                return Ok(());
            }
            self.shared.apply_latest_text(&mut state, false)
        };
        self.shared.run(actions);
        if let Some(jobs) = self.idle_jobs.lock().expect("idle job lock poisoned").as_ref() {
            let _ = jobs.send(revision);
        }
        Ok(())
    }

    pub fn counts(&self) -> AssistCounts {
        self.shared.lock().counts
    }

    /// Visible budget state, including the pause reason once a daily limit is reached.
    pub fn budget_usage(&self) -> BudgetUsage {
        self.shared.lock().budget.usage()
    }

    pub fn shutdown(&self) {
        let (in_flight, results) = {
            let mut state = self.shared.lock();
            state.closed = true;
            (state.in_flight.drain().map(|(_, in_flight)| in_flight).collect(), state.results.take())
        };
        drop(results);
        self.shared.run(Actions { start: Vec::new(), cancel: in_flight });
        self.idle_jobs.lock().expect("idle job lock poisoned").take();
        if self.shared.delivery_thread.get() != Some(&thread::current().id()) {
            drop(self.shared.in_callback.lock().unwrap_or_else(|poisoned| poisoned.into_inner()));
        }
    }
}

impl Drop for AssistSession {
    fn drop(&mut self) {
        self.shutdown();
    }
}

/// Process-wide, so a provider shared by several sessions never sees a request id twice (a late cancel for
/// one session's request must not hit another's).
pub(crate) static NEXT_REQUEST_ID: AtomicU64 = AtomicU64::new(1);

impl State {
    // Sent under the state lock, so results reach the delivery thread in the order they were composed.
    fn deliver(&mut self, result: AssistResult) {
        if let Some(results) = &self.results {
            let _ = results.send(result);
        }
    }

    fn take(&mut self, decision: Decision) -> Actions {
        let mut actions = Actions::default();
        for request_id in decision.cancel {
            actions.cancel.extend(self.in_flight.remove(&request_id));
        }
        for batch in decision.send {
            let (outcome, outcomes) = channel();
            self.in_flight.insert(batch.request_id, InFlight { call_id: batch.request_id, outcome });
            actions.start.push((batch, outcomes));
        }
        actions
    }
}

impl Shared {
    pub(crate) fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().expect("assist state lock poisoned")
    }

    pub(crate) fn envelope(&self, revision: u64, request_id: u64, model: String, outcome: AssistOutcome) -> AssistResult {
        AssistResult {
            revision,
            correlation: AssistCorrelation { field_id: self.config.field_id.clone(), revision, request_id },
            source: SuggestionSource::Assist { provider_id: self.provider.provider_id(), model, task: self.config.task },
            outcome,
            diagnostics: Vec::new(),
            sentences_sent: 0,
            rejected_no_op: 0,
            rejected_protected_token: 0,
            rejected_invalid_range: 0,
            rejected_name: 0,
            rejected_hedge: 0,
            rejected_dialect: 0,
            rejected_neighbour: 0,
            skipped_over_input_cap: 0,
            input_tokens: 0,
            output_tokens: 0,
            tokens_estimated: false,
            provider_ms: 0,
            repair_attempted: false,
            answered: Vec::new(),
            waiting_sentences: 0,
            sentences_reused: 0,
            sent_for_revision: 0,
        }
    }

    /// Moves `result` to the latest revision and fills it from every answer so far.
    fn compose_latest(state: &State, result: &mut AssistResult) {
        let composed = state.scheduler.compose(&state.latest_text);
        result.revision = state.latest;
        result.correlation.revision = state.latest;
        result.diagnostics = composed.diagnostics;
        result.answered =
            composed.answered.into_iter().map(|(utf16_start, utf16_end)| AnsweredSpan { utf16_start, utf16_end }).collect();
        result.waiting_sentences = composed.waiting;
        result.sentences_reused = composed.reused;
    }

    fn apply_latest_text(&self, state: &mut State, idle: bool) -> Actions {
        let decision = state.scheduler.on_text(&state.latest_text, idle, Instant::now(), state.latest);
        // Outside messaging a pause changes nothing shown unless it sends, so the host is not redrawn for nothing.
        if idle && !self.config.complete_on_idle && decision.send.is_empty() {
            return state.take(decision);
        }
        let mut result = self.envelope(state.latest, 0, String::new(), AssistOutcome::Completed);
        Self::compose_latest(state, &mut result);
        result.skipped_over_input_cap = decision.skipped_over_input_cap;
        if result.answered.is_empty() && result.waiting_sentences == 0 {
            result.outcome = AssistOutcome::NothingToSend;
        }
        state.deliver(result);
        state.take(decision)
    }

    /// Once a revision has stood for `debounce_ms`, a sentence being edited is sent, and in messaging the unfinished
    /// last sentence is eligible.
    fn run_idle_timer(self: &Arc<Self>, jobs: Receiver<u64>) {
        let idle = Duration::from_millis(u64::from(self.config.debounce_ms));
        while let Ok(mut revision) = jobs.recv() {
            loop {
                match jobs.recv_timeout(idle) {
                    Ok(newer) => revision = newer,
                    Err(RecvTimeoutError::Timeout) => break,
                    Err(RecvTimeoutError::Disconnected) => return,
                }
            }
            let actions = {
                let mut state = self.lock();
                if state.closed {
                    return;
                }
                if state.latest != revision {
                    state.counts.superseded += 1;
                    continue;
                }
                self.apply_latest_text(&mut state, true)
            };
            self.run(actions);
        }
    }

    /// Records a finished request (answers, or None for a failure that backs its sentences off), delivers
    /// `request_result`'s counters and outcome on the latest text, and returns what the scheduler releases next.
    pub(crate) fn finish(&self, state: &mut State, request_id: u64, mut request_result: AssistResult,
                         answers: Option<Vec<(String, SentenceAnswer)>>) -> Actions {
        state.in_flight.remove(&request_id);
        if state.closed {
            return Actions::default();
        }
        let answered_here = answers.as_ref().map_or(0, Vec::len) as u32;
        let decision = match answers {
            Some(answers) => state.scheduler.on_answer(request_id, answers),
            None => state.scheduler.on_failure(request_id, Instant::now()),
        };
        Self::compose_latest(state, &mut request_result);
        request_result.sentences_reused = request_result.sentences_reused.saturating_sub(answered_here);
        state.deliver(request_result);
        state.take(decision)
    }

    pub(crate) fn run(self: &Arc<Self>, actions: Actions) {
        for in_flight in actions.cancel {
            let _ = in_flight.outcome.send(CallOutcome::Cancelled);
            self.provider.cancel(in_flight.call_id);
        }
        for (batch, outcomes) in actions.start {
            let shared = Arc::clone(self);
            thread::spawn(move || shared.run_batch(batch, outcomes));
        }
    }
}
