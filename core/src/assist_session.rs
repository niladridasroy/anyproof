//! Automatic AI for one text field, separate from the grammar `ProofreadSession`: its own worker, its own
//! serialised delivery thread, the same latest-revision-only delivery. A newer submission cancels the request in
//! flight; a result for a revision that is no longer current is dropped, never re-anchored.

use crate::english_variant::{with_variant, EnglishVariant};
use crate::assist_budget::{AssistBudget, BudgetCounter, BudgetUsage};
use crate::assist_contract::*;
use crate::assist_guards::GuardSet;
use crate::assist_mapping::{map_suggestions, StructureViolation, CHARS_PER_TOKEN};
use crate::proofread_session::SessionError;
use crate::sentence_segmenter::{segment_sentences, Sentence};
use std::collections::hash_map::DefaultHasher;
use std::collections::HashSet;
use std::hash::{Hash, Hasher};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{channel, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex, OnceLock};
use std::thread::{self, ThreadId};
use std::time::{Duration, Instant};

/// Receives results one at a time on the session's delivery thread, with no session lock held. The host must
/// still compare `result.revision` with its own current revision and run its element/content gate.
#[uniffi::export(with_foreign)]
pub trait AssistListener: Send + Sync {
    fn on_assist_result(&self, result: AssistResult);
}

/// What to send after an edit. StrictDrop sends only sentences never sent before in this field (so suggestions
/// on unchanged sentences are lost with the stale result); ReRequestUnchanged resends every complete sentence.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ResendPolicy {
    StrictDrop,
    ReRequestUnchanged,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AssistConfig {
    pub field_id: String,
    pub task: AssistTask,
    pub timeout_ms: u32,
    pub debounce_ms: u32,
    pub resend_policy: ResendPolicy,
    pub budget: AssistBudget,
    /// Messaging composers: a request fires only after `debounce_ms` of idle (no edit, and the host resubmits on
    /// a selection change), so the unfinished last fragment counts as complete and the whole message is sent.
    pub complete_on_idle: bool,
    /// Fields under the Technical Writing profile: automatic AI rewriting is off, nothing is sent to the
    /// provider, and every submission is answered with `OffInTechnicalProfile`. Grammar is unaffected.
    pub technical_profile: bool,
    /// The writer's English, named in every request's instructions; None leaves the instructions unchanged.
    #[uniffi(default = None)]
    pub english_variant: Option<EnglishVariant>,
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

enum CallOutcome {
    Response(Result<AssistResponse, ProviderError>, u32),
    Cancelled,
}

struct InFlight {
    request_id: u64,
    revision: u64,
    outcome: Sender<CallOutcome>,
}

struct State {
    latest: u64,
    closed: bool,
    counts: AssistCounts,
    budget: BudgetCounter,
    in_flight: Option<InFlight>,
    /// Hashes of sentence text already sent for this field; memory only, used only for change detection.
    sent_hashes: HashSet<u64>,
}

struct Shared {
    state: Mutex<State>,
    in_callback: Mutex<()>,
    delivery_thread: OnceLock<ThreadId>,
    provider: Arc<dyn AssistProvider>,
    config: AssistConfig,
}

#[derive(uniffi::Object)]
pub struct AssistSession {
    shared: Arc<Shared>,
    jobs: Mutex<Option<Sender<(u64, String)>>>,
}

#[uniffi::export]
impl AssistSession {
    #[uniffi::constructor]
    pub fn new(provider: Arc<dyn AssistProvider>, listener: Arc<dyn AssistListener>, config: AssistConfig) -> Arc<Self> {
        let shared = Arc::new(Shared {
            state: Mutex::new(State {
                latest: 0,
                closed: false,
                counts: AssistCounts::default(),
                budget: BudgetCounter::new(config.budget),
                in_flight: None,
                sent_hashes: HashSet::new(),
            }),
            in_callback: Mutex::new(()),
            delivery_thread: OnceLock::new(),
            provider,
            config,
        });
        let (jobs, job_receiver) = channel::<(u64, String)>();
        let (results, result_receiver) = channel::<AssistResult>();
        let worker = Arc::clone(&shared);
        thread::spawn(move || {
            let debounce = Duration::from_millis(u64::from(worker.config.debounce_ms));
            while let Ok(mut job) = job_receiver.recv() {
                loop {
                    match job_receiver.recv_timeout(debounce) {
                        Ok(newer) => job = newer,
                        Err(RecvTimeoutError::Timeout) => break,
                        Err(RecvTimeoutError::Disconnected) => return,
                    }
                }
                let (revision, text) = job;
                if worker.lock().latest != revision {
                    worker.lock().counts.superseded += 1;
                    continue;
                }
                if let Some(result) = worker.run_request(revision, &text) {
                    if results.send(result).is_err() {
                        break;
                    }
                }
            }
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
        Arc::new(Self { shared, jobs: Mutex::new(Some(jobs)) })
    }

    /// Records `revision` as current, cancels any request for an older revision, and queues the snapshot.
    pub fn submit(&self, text: String, revision: u64) -> Result<(), SessionError> {
        let superseded = {
            let mut state = self.shared.lock();
            if state.closed {
                return Err(SessionError::SessionClosed);
            }
            if revision <= state.latest {
                return Err(SessionError::RevisionNotNewer { submitted: revision, latest: state.latest });
            }
            state.latest = revision;
            state.in_flight.take_if(|in_flight| in_flight.revision < revision)
        };
        if let Some(in_flight) = superseded {
            let _ = in_flight.outcome.send(CallOutcome::Cancelled);
            self.shared.provider.cancel(in_flight.request_id);
        }
        match self.jobs.lock().expect("job lock poisoned").as_ref() {
            Some(jobs) if jobs.send((revision, text)).is_ok() => Ok(()),
            _ => Err(SessionError::SessionClosed),
        }
    }

    pub fn counts(&self) -> AssistCounts {
        self.shared.lock().counts
    }

    /// Visible budget state, including the pause reason once a daily limit is reached.
    pub fn budget_usage(&self) -> BudgetUsage {
        self.shared.lock().budget.usage()
    }

    pub fn shutdown(&self) {
        let in_flight = {
            let mut state = self.shared.lock();
            state.closed = true;
            state.in_flight.take()
        };
        if let Some(in_flight) = in_flight {
            let _ = in_flight.outcome.send(CallOutcome::Cancelled);
            self.shared.provider.cancel(in_flight.request_id);
        }
        self.jobs.lock().expect("job lock poisoned").take();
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
static NEXT_REQUEST_ID: AtomicU64 = AtomicU64::new(1);

fn text_hash(text: &str) -> u64 {
    let mut hasher = DefaultHasher::new();
    text.hash(&mut hasher);
    hasher.finish()
}

fn estimate_tokens(chars: usize) -> u32 {
    (chars as u32).div_ceil(CHARS_PER_TOKEN)
}

impl Shared {
    fn lock(&self) -> std::sync::MutexGuard<'_, State> {
        self.state.lock().expect("assist state lock poisoned")
    }

    fn envelope(&self, revision: u64, request_id: u64, model: String, outcome: AssistOutcome) -> AssistResult {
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
        }
    }

    /// Selects, budgets and sends one request, with one repair attempt after a structure violation; None when it
    /// was cancelled by a newer revision.
    fn run_request(self: &Arc<Self>, revision: u64, snapshot: &str) -> Option<AssistResult> {
        if self.config.technical_profile {
            return Some(self.envelope(revision, 0, String::new(), AssistOutcome::OffInTechnicalProfile));
        }
        let instructions = with_variant(assist_instructions(self.config.task), self.config.english_variant);
        let budget = self.lock().budget.budget();
        let (sent, skipped) = {
            let mut state = self.lock();
            let candidates: Vec<Sentence> = segment_sentences(snapshot)
                .into_iter()
                .filter(|sentence| sentence.complete || self.config.complete_on_idle)
                .filter(|sentence| {
                    self.config.resend_policy == ResendPolicy::ReRequestUnchanged
                        || !state.sent_hashes.contains(&text_hash(&sentence.text))
                })
                .collect();
            if candidates.is_empty() {
                return Some(self.envelope(revision, 0, String::new(), AssistOutcome::NothingToSend));
            }
            if let Err(reason) = state.budget.admit() {
                state.counts.paused += 1;
                return Some(self.envelope(revision, 0, String::new(), AssistOutcome::Paused { reason }));
            }
            let mut input_chars = 0usize;
            let (sent, oversized): (Vec<Sentence>, Vec<Sentence>) = candidates.into_iter().partition(|sentence| {
                let fits = input_chars + sentence.text.chars().count() <= budget.max_input_chars as usize;
                if fits {
                    input_chars += sentence.text.chars().count();
                }
                fits
            });
            if sent.is_empty() {
                let mut result = self.envelope(revision, 0, String::new(), AssistOutcome::NothingToSend);
                result.skipped_over_input_cap = oversized.len() as u32;
                return Some(result);
            }
            for sentence in &sent {
                state.sent_hashes.insert(text_hash(&sentence.text));
            }
            state.counts.requests += 1;
            state.counts.sentences_sent += sent.len() as u64;
            state.budget.record_request();
            (sent, oversized.len() as u32)
        };
        let sentences: Vec<AssistSentence> = sent
            .iter()
            .enumerate()
            .map(|(index, sentence)| AssistSentence { sentence_id: index as u32, text: sentence.text.clone(), is_context: false })
            .collect();
        let sent_chars: usize = sent.iter().map(|sentence| sentence.text.chars().count()).sum();
        let mut attempt_instructions = instructions;
        let mut spent = (0u32, 0u32, false);
        let mut repaired = false;
        loop {
            let input_estimate = estimate_tokens(attempt_instructions.chars().count() + sent_chars);
            let request = AssistRequest {
                correlation: AssistCorrelation {
                    field_id: self.config.field_id.clone(),
                    revision,
                    request_id: NEXT_REQUEST_ID.fetch_add(1, Ordering::Relaxed),
                },
                task: self.config.task,
                instructions: attempt_instructions.clone(),
                sentences: sentences.clone(),
                max_output_tokens: budget.max_output_tokens,
            };
            let (mut result, violation) = match self.attempt(request, snapshot, &sent, input_estimate) {
                Attempt::Cancelled => return None,
                Attempt::Done(result) => (result, None),
                Attempt::Rejected(result, violation) => (result, Some(violation)),
            };
            result.input_tokens += spent.0;
            result.output_tokens += spent.1;
            result.tokens_estimated |= spent.2;
            result.repair_attempted = repaired;
            result.sentences_sent = sent.len() as u32;
            result.skipped_over_input_cap = skipped;
            let Some(violation) = violation else { return Some(result) };
            let mut state = self.lock();
            if repaired || state.latest != revision || state.budget.admit().is_err() {
                state.counts.schema_violations += 1;
                return Some(result);
            }
            state.budget.record_request();
            state.counts.requests += 1;
            state.counts.repairs += 1;
            drop(state);
            spent = (result.input_tokens, result.output_tokens, result.tokens_estimated);
            attempt_instructions = with_variant(repair_instructions(self.config.task, violation, sent.len()), self.config.english_variant);
            repaired = true;
        }
    }

    /// One provider call: registers it as in flight so a newer revision can cancel it, waits up to the timeout,
    /// maps the response and records its tokens. A structure violation is returned for the caller to repair.
    fn attempt(self: &Arc<Self>, request: AssistRequest, snapshot: &str, sent: &[Sentence], input_estimate: u32) -> Attempt {
        let revision = request.correlation.revision;
        let request_id = request.correlation.request_id;
        let max_output_tokens = request.max_output_tokens;
        let (outcome_sender, outcome_receiver) = channel::<CallOutcome>();
        {
            let mut state = self.lock();
            if state.latest != revision {
                return Attempt::Cancelled;
            }
            state.in_flight = Some(InFlight { request_id, revision, outcome: outcome_sender.clone() });
        }
        let provider = Arc::clone(&self.provider);
        let call_shared = Arc::clone(self);
        thread::spawn(move || {
            let started = Instant::now();
            let response = provider.generate(request);
            let elapsed = started.elapsed().as_millis().min(u128::from(u32::MAX)) as u32;
            if outcome_sender.send(CallOutcome::Response(response, elapsed)).is_err() {
                call_shared.lock().counts.late_ignored += 1;
            }
        });
        let outcome = outcome_receiver.recv_timeout(Duration::from_millis(u64::from(self.config.timeout_ms)));
        let mut state = self.lock();
        state.in_flight.take_if(|in_flight| in_flight.request_id == request_id);
        let mut violation = None;
        let mut result = match outcome {
            Ok(CallOutcome::Cancelled) | Ok(CallOutcome::Response(Err(ProviderError::Cancelled), _)) => {
                state.counts.cancelled += 1;
                state.budget.record_tokens(input_estimate);
                state.counts.tokens += u64::from(input_estimate);
                return Attempt::Cancelled;
            }
            Err(_) => {
                state.counts.timeouts += 1;
                drop(state);
                self.provider.cancel(request_id);
                state = self.lock();
                self.envelope(revision, request_id, String::new(), AssistOutcome::TimedOut)
            }
            Ok(CallOutcome::Response(Err(ProviderError::SchemaViolation), _)) => {
                violation = Some(None);
                self.envelope(revision, request_id, String::new(), AssistOutcome::SchemaViolation)
            }
            Ok(CallOutcome::Response(Err(error), _)) => {
                state.counts.provider_failures += 1;
                self.envelope(revision, request_id, String::new(), AssistOutcome::ProviderFailed { error })
            }
            Ok(CallOutcome::Response(Ok(response), elapsed)) => {
                let mut result = self.envelope(revision, request_id, response.model.clone(), AssistOutcome::Completed);
                result.provider_ms = elapsed;
                let output_chars: usize = response
                    .items
                    .iter()
                    .map(|item| item.category.len() + item.rewrite.as_deref().map_or(0, |rewrite| rewrite.chars().count()))
                    .sum();
                result.tokens_estimated = response.input_tokens.is_none() || response.output_tokens.is_none();
                result.output_tokens = response.output_tokens.unwrap_or_else(|| estimate_tokens(output_chars));
                match map_suggestions(snapshot, sent, &(0..sent.len()).collect::<Vec<_>>(), &response.items, max_output_tokens, GuardSet::ALL) {
                    Ok(mapped) => {
                        result.diagnostics = mapped.diagnostics;
                        result.rejected_no_op = mapped.rejected_no_op;
                        result.rejected_protected_token = mapped.rejected_protected_token;
                        result.rejected_invalid_range = mapped.rejected_invalid_range;
                        result.rejected_name = mapped.rejected_name;
                        result.rejected_hedge = mapped.rejected_hedge;
                        result.rejected_dialect = mapped.rejected_dialect;
                        result.rejected_neighbour = mapped.rejected_neighbour;
                    }
                    Err(structure) => {
                        violation = Some(Some(structure));
                        result.outcome = AssistOutcome::SchemaViolation;
                    }
                }
                result.input_tokens = response.input_tokens.unwrap_or(input_estimate);
                result
            }
        };
        if result.input_tokens == 0 {
            result.input_tokens = input_estimate;
            result.tokens_estimated = true;
        }
        let tokens = result.input_tokens + result.output_tokens;
        state.budget.record_tokens(tokens);
        state.counts.tokens += u64::from(tokens);
        match violation {
            Some(structure) => Attempt::Rejected(result, structure),
            None => Attempt::Done(result),
        }
    }
}

enum Attempt {
    Done(AssistResult),
    /// Failed structure validation (None: the provider itself reported a schema violation).
    Rejected(AssistResult, Option<StructureViolation>),
    Cancelled,
}
