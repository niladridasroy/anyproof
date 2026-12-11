use crate::diagnostic::CheckResult;
use crate::english_variant::EnglishVariant;
use crate::harper_grammar_engine::{GrammarEngine, HarperGrammarEngine};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::mpsc::{channel, Sender};
use std::sync::{Arc, Mutex, OnceLock};
use std::thread::{self, ThreadId};
use harper_core::Dialect;

/// Receives results on the session's delivery thread, one at a time, in strictly increasing revision order.
/// A result was the newest submitted revision when the delivery decision was taken, but a newer submission may
/// land before the callback runs: the host must still compare `result.revision` with its own current revision
/// before drawing or writing. The callback runs with no session lock held, may call `submit`, and should hand off
/// asynchronously (never a synchronous dispatch to the main thread).
#[uniffi::export(with_foreign)]
pub trait ResultListener: Send + Sync {
    fn on_result(&self, result: CheckResult);
}

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum SessionError {
    #[error("revision {submitted} is not newer than {latest}")]
    RevisionNotNewer { submitted: u64, latest: u64 },
    #[error("session is shut down")]
    SessionClosed,
}

#[derive(Default)]
struct RevisionState {
    latest: u64,
    closed: bool,
    delivered: u64,
    superseded: u64,
    callback_failures: u64,
}

/// Called with each revision at the moment its delivery is decided; test instrumentation only.
pub type DecisionProbe = Arc<dyn Fn(u64) + Send + Sync>;

struct Shared {
    state: Mutex<RevisionState>,
    /// Held for the duration of each callback, so shutdown can wait for one already in flight.
    in_callback: Mutex<()>,
    delivery_thread: OnceLock<ThreadId>,
    decision_probe: Option<DecisionProbe>,
}

/// Asynchronous checking for one text field. Analysis runs on a worker thread; results are delivered on a
/// separate serial thread, so `submit` never waits for the host and the host's callback never holds a lock.
#[derive(uniffi::Object)]
pub struct ProofreadSession {
    shared: Arc<Shared>,
    jobs: Mutex<Option<Sender<(u64, String)>>>,
}

#[uniffi::export]
impl ProofreadSession {
    #[uniffi::constructor]
    pub fn new(listener: Arc<dyn ResultListener>) -> Arc<Self> {
        Self::start(listener, None, Dialect::American)
    }

    /// Accepts the spellings of the writer's English instead of American only.
    #[uniffi::constructor]
    pub fn with_variant(listener: Arc<dyn ResultListener>, variant: EnglishVariant) -> Arc<Self> {
        Self::start(listener, None, variant.dialect())
    }

    /// Records `revision` (starting at 1, strictly increasing) as current and queues it. Never waits for a callback.
    pub fn submit(&self, text: String, revision: u64) -> Result<(), SessionError> {
        {
            let mut state = self.shared.state.lock().expect("revision lock poisoned");
            if state.closed {
                return Err(SessionError::SessionClosed);
            }
            if revision <= state.latest {
                return Err(SessionError::RevisionNotNewer { submitted: revision, latest: state.latest });
            }
            state.latest = revision;
        }
        match self.jobs.lock().expect("job lock poisoned").as_ref() {
            Some(jobs) if jobs.send((revision, text)).is_ok() => Ok(()),
            _ => Err(SessionError::SessionClosed),
        }
    }

    /// Stops the session. After it returns no callback runs again, including one that was already in flight
    /// (unless called from inside that callback, which cannot wait for itself).
    pub fn shutdown(&self) {
        self.shared.state.lock().expect("revision lock poisoned").closed = true;
        self.jobs.lock().expect("job lock poisoned").take();
        if self.shared.delivery_thread.get() != Some(&thread::current().id()) {
            drop(self.shared.in_callback.lock().unwrap_or_else(|poisoned| poisoned.into_inner()));
        }
    }

    /// Delivered, superseded, and callbacks that panicked (contained), for instrumentation.
    pub fn counts(&self) -> Vec<u64> {
        let state = self.shared.state.lock().expect("revision lock poisoned");
        vec![state.delivered, state.superseded, state.callback_failures]
    }
}

impl ProofreadSession {
    /// Rust-only constructor that reports each delivery decision, so tests can check the delivery contract.
    pub fn with_decision_probe(listener: Arc<dyn ResultListener>, probe: DecisionProbe) -> Arc<Self> {
        Self::start(listener, Some(probe), Dialect::American)
    }

    fn start(listener: Arc<dyn ResultListener>, decision_probe: Option<DecisionProbe>, dialect: Dialect) -> Arc<Self> {
        let shared = Arc::new(Shared {
            state: Mutex::new(RevisionState::default()),
            in_callback: Mutex::new(()),
            delivery_thread: OnceLock::new(),
            decision_probe,
        });
        let (jobs, job_receiver) = channel::<(u64, String)>();
        let (results, result_receiver) = channel::<CheckResult>();
        let worker = Arc::clone(&shared);
        thread::spawn(move || {
            let mut engine = HarperGrammarEngine::with_dialect(dialect);
            for (revision, text) in job_receiver {
                if !worker.is_latest(revision) {
                    worker.state.lock().expect("revision lock poisoned").superseded += 1;
                    continue;
                }
                let (diagnostics, rejected_spans, rejected_edits) = engine.check(&text);
                if results.send(CheckResult { revision, diagnostics, rejected_spans, rejected_edits }).is_err() {
                    break;
                }
            }
        });
        let delivery = Arc::clone(&shared);
        thread::spawn(move || {
            let _ = delivery.delivery_thread.set(thread::current().id());
            for result in result_receiver {
                let _gate = delivery.in_callback.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
                {
                    let mut state = delivery.state.lock().expect("revision lock poisoned");
                    if state.closed {
                        break;
                    }
                    if result.revision != state.latest {
                        state.superseded += 1;
                        continue;
                    }
                    state.delivered += 1;
                    if let Some(probe) = &delivery.decision_probe {
                        probe(result.revision);
                    }
                }
                // No session lock is held here; a panicking callback is contained and delivery continues.
                if catch_unwind(AssertUnwindSafe(|| listener.on_result(result))).is_err() {
                    delivery.state.lock().expect("revision lock poisoned").callback_failures += 1;
                }
            }
        });
        Arc::new(Self { shared, jobs: Mutex::new(Some(jobs)) })
    }
}

impl Shared {
    fn is_latest(&self, revision: u64) -> bool {
        self.state.lock().expect("revision lock poisoned").latest == revision
    }
}

impl Drop for ProofreadSession {
    fn drop(&mut self) {
        self.shutdown();
    }
}
