//! Delivery is decided under the session lock, the host callback runs with no lock held.

use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::thread;
use std::time::{Duration, Instant};
use wa_core::diagnostic::CheckResult;
use wa_core::proofread_session::{ProofreadSession, ResultListener, SessionError};

const SUBMISSIONS: u64 = 3_000;

/// Deterministic pseudo-random sleeps, so a failure can be replayed.
fn jitter_micros(seed: &mut u64, max: u64) -> u64 {
    *seed ^= *seed << 13;
    *seed ^= *seed >> 7;
    *seed ^= *seed << 17;
    *seed % max
}

fn percentile(values: &mut [f64], fraction: f64) -> f64 {
    values.sort_by(f64::total_cmp);
    values[((values.len() - 1) as f64 * fraction).round() as usize]
}

fn wait_until(condition: impl Fn() -> bool, seconds: u64) -> bool {
    let deadline = Instant::now() + Duration::from_secs(seconds);
    while !condition() && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(5));
    }
    condition()
}

/// Records callbacks and checks serialisation and ordering from inside the callback.
struct Recorder {
    running: AtomicUsize,
    overlapping: AtomicU64,
    out_of_order: AtomicU64,
    last: AtomicU64,
    revisions: Mutex<Vec<u64>>,
    delay: Duration,
}

impl Recorder {
    fn new(delay: Duration) -> Arc<Self> {
        Arc::new(Self {
            running: AtomicUsize::new(0), overlapping: AtomicU64::new(0), out_of_order: AtomicU64::new(0),
            last: AtomicU64::new(0), revisions: Mutex::new(Vec::new()), delay,
        })
    }
}

impl ResultListener for Recorder {
    fn on_result(&self, result: CheckResult) {
        if self.running.fetch_add(1, Ordering::SeqCst) > 0 {
            self.overlapping.fetch_add(1, Ordering::SeqCst);
        }
        if result.revision <= self.last.swap(result.revision, Ordering::SeqCst) {
            self.out_of_order.fetch_add(1, Ordering::SeqCst);
        }
        self.revisions.lock().unwrap().push(result.revision);
        thread::sleep(self.delay);
        self.running.fetch_sub(1, Ordering::SeqCst);
    }
}

#[test]
fn delivery_decisions_are_never_stale_and_callbacks_are_serial_and_ordered() {
    let submitted = Arc::new(AtomicU64::new(0));
    let stale_decisions = Arc::new(AtomicU64::new(0));
    let probe_submitted = Arc::clone(&submitted);
    let probe_stale = Arc::clone(&stale_decisions);
    let recorder = Recorder::new(Duration::from_micros(300));
    // A decision is stale if a newer revision's submit had already returned when it was taken.
    let session = ProofreadSession::with_decision_probe(recorder.clone(), Arc::new(move |revision| {
        if revision < probe_submitted.load(Ordering::SeqCst) {
            probe_stale.fetch_add(1, Ordering::SeqCst);
        }
    }));
    session.submit("Warm up.".into(), 1).unwrap();
    submitted.store(1, Ordering::SeqCst);
    assert!(wait_until(|| !recorder.revisions.lock().unwrap().is_empty(), 30));
    let mut seed = 0x9E37_79B9_7F4A_7C15u64;
    for revision in 2..=SUBMISSIONS {
        session.submit(format!("Revision {revision} has teh error and a apple. \u{1F44D}\u{1F3FD} Its fine."), revision).unwrap();
        submitted.store(revision, Ordering::SeqCst);
        // Gaps must sometimes exceed one check (~1.6 ms) so deliveries interleave by design, not by OS sleep overshoot.
        thread::sleep(Duration::from_micros(jitter_micros(&mut seed, 4_000)));
    }
    assert!(wait_until(|| recorder.revisions.lock().unwrap().last() == Some(&SUBMISSIONS), 30), "final revision delivered");
    let counts = session.counts();
    println!("submitted={SUBMISSIONS} delivered={} superseded={} stale_decisions={} overlapping={} out_of_order={}",
             counts[0], counts[1], stale_decisions.load(Ordering::SeqCst), recorder.overlapping.load(Ordering::SeqCst),
             recorder.out_of_order.load(Ordering::SeqCst));
    assert_eq!(stale_decisions.load(Ordering::SeqCst), 0);
    assert_eq!(recorder.overlapping.load(Ordering::SeqCst), 0);
    assert_eq!(recorder.out_of_order.load(Ordering::SeqCst), 0);
    assert_eq!(counts[0] + counts[1], SUBMISSIONS);
    assert!(counts[0] > SUBMISSIONS / 10 && counts[1] > SUBMISSIONS / 10, "submissions must interleave with deliveries");
}

#[test]
fn slow_callback_does_not_block_submit() {
    let recorder = Recorder::new(Duration::from_millis(50));
    let session = ProofreadSession::new(recorder.clone());
    session.submit("Warm up.".into(), 1).unwrap();
    assert!(wait_until(|| !recorder.revisions.lock().unwrap().is_empty(), 30));
    let mut waits = Vec::new();
    for revision in 2..=200u64 {
        let start = Instant::now();
        session.submit(format!("text {revision} has teh error"), revision).unwrap();
        waits.push(start.elapsed().as_secs_f64() * 1000.0);
        thread::sleep(Duration::from_millis(7));
    }
    let (p50, p95) = (percentile(&mut waits.clone(), 0.5), percentile(&mut waits, 0.95));
    println!("submit_wait_ms_with_50ms_callback p50={p50:.4} p95={p95:.4}");
    assert!(p95 < 1.0, "submit must not wait for the 50 ms callback");
}

/// A callback that submits a newer revision itself, once.
struct Resubmitter {
    session: OnceLock<Arc<ProofreadSession>>,
    resubmitted: AtomicBool,
    revisions: Mutex<Vec<u64>>,
}

impl ResultListener for Resubmitter {
    fn on_result(&self, result: CheckResult) {
        self.revisions.lock().unwrap().push(result.revision);
        if !self.resubmitted.swap(true, Ordering::SeqCst) {
            if let Some(session) = self.session.get() {
                session.submit("Submitted from inside the callback.".into(), result.revision + 1).unwrap();
            }
        }
    }
}

#[test]
fn callback_can_submit_without_deadlock() {
    let listener = Arc::new(Resubmitter { session: OnceLock::new(), resubmitted: AtomicBool::new(false), revisions: Mutex::new(Vec::new()) });
    let session = ProofreadSession::new(listener.clone());
    let _ = listener.session.set(Arc::clone(&session));
    session.submit("First.".into(), 1).unwrap();
    assert!(wait_until(|| listener.revisions.lock().unwrap().as_slice() == [1, 2], 30), "re-entrant submit delivered");
}

/// Panics on the first result, then records the rest.
struct PanicsOnce {
    panicked: AtomicBool,
    revisions: Mutex<Vec<u64>>,
}

impl ResultListener for PanicsOnce {
    fn on_result(&self, result: CheckResult) {
        if !self.panicked.swap(true, Ordering::SeqCst) {
            panic!("host callback failure");
        }
        self.revisions.lock().unwrap().push(result.revision);
    }
}

#[test]
fn panicking_callback_is_contained_and_delivery_continues() {
    let listener = Arc::new(PanicsOnce { panicked: AtomicBool::new(false), revisions: Mutex::new(Vec::new()) });
    let session = ProofreadSession::new(listener.clone());
    session.submit("First.".into(), 1).unwrap();
    assert!(wait_until(|| session.counts()[2] == 1, 30), "the panic is counted");
    session.submit("Second.".into(), 2).unwrap();
    assert!(wait_until(|| listener.revisions.lock().unwrap().as_slice() == [2], 30), "delivery continues after a panic");
}

/// A slow callback that flags any callback starting after shutdown returned.
struct ShutdownWatcher {
    shut_down: AtomicBool,
    after_shutdown: AtomicU64,
    started: AtomicU64,
}

impl ResultListener for ShutdownWatcher {
    fn on_result(&self, _: CheckResult) {
        if self.shut_down.load(Ordering::SeqCst) {
            self.after_shutdown.fetch_add(1, Ordering::SeqCst);
        }
        self.started.fetch_add(1, Ordering::SeqCst);
        thread::sleep(Duration::from_millis(200));
    }
}

#[test]
fn shutdown_waits_for_the_callback_in_flight_and_stops_further_callbacks() {
    let watcher = Arc::new(ShutdownWatcher { shut_down: AtomicBool::new(false), after_shutdown: AtomicU64::new(0), started: AtomicU64::new(0) });
    let session = ProofreadSession::new(watcher.clone());
    session.submit("First.".into(), 1).unwrap();
    assert!(wait_until(|| watcher.started.load(Ordering::SeqCst) == 1, 30));
    for revision in 2..=20u64 {
        session.submit(format!("More text {revision}."), revision).unwrap();
    }
    let start = Instant::now();
    session.shutdown();
    watcher.shut_down.store(true, Ordering::SeqCst);
    let waited_ms = start.elapsed().as_millis();
    thread::sleep(Duration::from_millis(500));
    println!("shutdown_waited_ms={waited_ms} callbacks_after_shutdown={}", watcher.after_shutdown.load(Ordering::SeqCst));
    assert_eq!(watcher.after_shutdown.load(Ordering::SeqCst), 0);
    assert!(matches!(session.submit("late".into(), 99), Err(SessionError::SessionClosed)));
}

/// Shuts the session down from inside its own callback, which must not deadlock.
struct ShutsDownInside {
    session: OnceLock<Arc<ProofreadSession>>,
    done: AtomicBool,
}

impl ResultListener for ShutsDownInside {
    fn on_result(&self, _: CheckResult) {
        if let Some(session) = self.session.get() {
            session.shutdown();
        }
        self.done.store(true, Ordering::SeqCst);
    }
}

#[test]
fn shutdown_from_inside_a_callback_does_not_deadlock() {
    let listener = Arc::new(ShutsDownInside { session: OnceLock::new(), done: AtomicBool::new(false) });
    let session = ProofreadSession::new(listener.clone());
    let _ = listener.session.set(Arc::clone(&session));
    session.submit("First.".into(), 1).unwrap();
    assert!(wait_until(|| listener.done.load(Ordering::SeqCst), 30));
}

#[test]
fn stale_or_repeated_revisions_are_refused() {
    let session = ProofreadSession::new(Recorder::new(Duration::ZERO));
    assert!(session.submit("one".into(), 2).is_ok());
    assert!(matches!(session.submit("two".into(), 2), Err(SessionError::RevisionNotNewer { .. })));
    assert!(matches!(session.submit("old".into(), 1), Err(SessionError::RevisionNotNewer { .. })));
    assert!(matches!(session.submit("zero".into(), 0), Err(SessionError::RevisionNotNewer { .. })));
}
