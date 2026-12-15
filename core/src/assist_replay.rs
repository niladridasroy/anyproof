//! Test driver: replays a scripted editing session through an `AssistSession` and reports counts and timings only.

use crate::assist_contract::{AssistOutcome, AssistProvider, AssistResult};
use crate::assist_session::{AssistConfig, AssistListener, AssistSession};
use crate::sentence_segmenter::segment_sentences;
use crate::utf16_mapping::utf16_substring;
use std::collections::HashSet;
use std::sync::{Arc, Condvar, Mutex};
use std::thread;
use std::time::{Duration, Instant};

/// One revision of the field. `settle` means the writer stops and waits for suggestions (up to the wait cap).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ReplayStep {
    pub text: String,
    pub pause_ms: u32,
    pub settle: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ReplayScript {
    pub session_id: String,
    pub steps: Vec<ReplayStep>,
}

/// Text-free measurement of one step; cumulative counters are the session's totals after the step.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct StepMeasurement {
    pub session_id: String,
    pub step: u32,
    pub settled: bool,
    pub delivered: bool,
    pub outcome: String,
    pub latency_ms: u32,
    pub provider_ms: u32,
    pub complete_sentences: u32,
    pub sentences_sent: u32,
    pub suggestions_visible: u32,
    pub lost: u32,
    pub regenerated: u32,
    pub original_mismatches: u32,
    pub rejected_no_op: u32,
    pub rejected_protected_token: u32,
    pub rejected_invalid_range: u32,
    pub tokens_estimated: bool,
    pub total_requests: u64,
    pub total_tokens: u64,
    pub total_cancelled: u64,
    pub total_stale_dropped: u64,
    pub total_timeouts: u64,
    pub total_late_ignored: u64,
    pub total_schema_violations: u64,
    pub repair_attempted: bool,
    pub total_repairs: u64,
}

#[derive(Default)]
struct ResultInbox {
    results: Mutex<Vec<AssistResult>>,
    arrived: Condvar,
}

impl AssistListener for ResultInbox {
    fn on_assist_result(&self, result: AssistResult) {
        self.results.lock().expect("inbox lock poisoned").push(result);
        self.arrived.notify_all();
    }
}

impl ResultInbox {
    /// The first result for `revision` with nothing left waiting, or that reports why it stopped.
    fn wait_for(&self, revision: u64, deadline: Instant) -> Option<AssistResult> {
        let mut results = self.results.lock().expect("inbox lock poisoned");
        loop {
            let settled = |result: &&AssistResult| {
                result.revision == revision && (result.waiting_sentences == 0 || result.outcome != AssistOutcome::Completed)
            };
            if let Some(found) = results.iter().find(settled) {
                return Some(found.clone());
            }
            let remaining = deadline.checked_duration_since(Instant::now())?;
            results = self.arrived.wait_timeout(results, remaining).expect("inbox lock poisoned").0;
        }
    }
}

/// Diagnostics whose range does not hold exactly their `original` (and their edit's `original`) in `snapshot`.
fn original_mismatches(snapshot: &str, result: &AssistResult) -> u32 {
    let sentence_ranges: HashSet<(u32, u32)> =
        segment_sentences(snapshot).iter().map(|sentence| (sentence.utf16_start, sentence.utf16_end)).collect();
    result
        .diagnostics
        .iter()
        .filter(|diagnostic| {
            let at_range = utf16_substring(snapshot, diagnostic.utf16_start, diagnostic.utf16_end);
            at_range.as_deref() != Some(diagnostic.original.as_str())
                || !sentence_ranges.contains(&(diagnostic.utf16_start, diagnostic.utf16_end))
                || diagnostic.edits.iter().any(|edit| edit.original != diagnostic.original)
        })
        .count() as u32
}

/// Replays `script`; a settled step waits at most `settle_wait_ms` for its own revision's result.
#[uniffi::export]
pub fn replay_script(provider: Arc<dyn AssistProvider>, config: AssistConfig, script: ReplayScript, settle_wait_ms: u32)
    -> Vec<StepMeasurement> {
    let inbox = Arc::new(ResultInbox::default());
    let session = AssistSession::new(provider, Arc::clone(&inbox) as Arc<dyn AssistListener>, config);
    let mut previously_visible: HashSet<String> = HashSet::new();
    let mut measurements = Vec::new();
    for (index, step) in script.steps.iter().enumerate() {
        let revision = index as u64 + 1;
        let started = Instant::now();
        session.submit(step.text.clone(), revision).expect("replay revisions increase");
        let present: HashSet<String> = segment_sentences(&step.text).into_iter().map(|sentence| sentence.text).collect();
        let complete_sentences = segment_sentences(&step.text).iter().filter(|sentence| sentence.complete).count() as u32;
        let mut measurement = StepMeasurement {
            session_id: script.session_id.clone(),
            step: index as u32 + 1,
            settled: step.settle,
            delivered: false,
            outcome: String::new(),
            latency_ms: 0,
            provider_ms: 0,
            complete_sentences,
            sentences_sent: 0,
            suggestions_visible: 0,
            lost: 0,
            regenerated: 0,
            original_mismatches: 0,
            rejected_no_op: 0,
            rejected_protected_token: 0,
            rejected_invalid_range: 0,
            tokens_estimated: false,
            total_requests: 0,
            total_tokens: 0,
            total_cancelled: 0,
            total_stale_dropped: 0,
            total_timeouts: 0,
            total_late_ignored: 0,
            total_schema_violations: 0,
            repair_attempted: false,
            total_repairs: 0,
        };
        if step.settle {
            let deadline = started + Duration::from_millis(u64::from(settle_wait_ms));
            let visible: HashSet<String> = match inbox.wait_for(revision, deadline) {
                Some(result) => {
                    measurement.delivered = true;
                    measurement.latency_ms = started.elapsed().as_millis() as u32;
                    measurement.outcome = format!("{:?}", result.outcome);
                    measurement.provider_ms = result.provider_ms;
                    measurement.sentences_sent = result.sentences_sent;
                    measurement.original_mismatches = original_mismatches(&step.text, &result);
                    measurement.rejected_no_op = result.rejected_no_op;
                    measurement.rejected_protected_token = result.rejected_protected_token;
                    measurement.rejected_invalid_range = result.rejected_invalid_range;
                    measurement.tokens_estimated = result.tokens_estimated;
                    measurement.repair_attempted = result.repair_attempted;
                    result.diagnostics.iter().map(|diagnostic| diagnostic.original.clone()).collect()
                }
                None => HashSet::new(),
            };
            let carried: Vec<&String> = previously_visible.iter().filter(|sentence| present.contains(*sentence)).collect();
            measurement.regenerated = carried.iter().filter(|sentence| visible.contains(**sentence)).count() as u32;
            measurement.lost = carried.len() as u32 - measurement.regenerated;
            measurement.suggestions_visible = visible.len() as u32;
            previously_visible = visible;
            // Let the pause run out so the next edit lands at the scripted time, not as soon as a result is shown.
            thread::sleep(Duration::from_millis(u64::from(step.pause_ms)).saturating_sub(started.elapsed()));
        } else {
            thread::sleep(Duration::from_millis(u64::from(step.pause_ms)));
        }
        let counts = session.counts();
        measurement.total_requests = counts.requests;
        measurement.total_tokens = counts.tokens;
        measurement.total_cancelled = counts.cancelled;
        measurement.total_stale_dropped = counts.stale_dropped;
        measurement.total_timeouts = counts.timeouts;
        measurement.total_late_ignored = counts.late_ignored;
        measurement.total_schema_violations = counts.schema_violations;
        measurement.total_repairs = counts.repairs;
        measurements.push(measurement);
    }
    session.shutdown();
    measurements
}

#[uniffi::export]
pub fn replay_csv_header() -> String {
    concat!(
        "label,session_id,step,settled,delivered,outcome,latency_ms,provider_ms,complete_sentences,sentences_sent,",
        "suggestions_visible,lost,regenerated,original_mismatches,rejected_no_op,rejected_protected_token,",
        "rejected_invalid_range,tokens_estimated,total_requests,total_tokens,total_cancelled,total_stale_dropped,",
        "total_timeouts,total_late_ignored,total_schema_violations,repair_attempted,total_repairs"
    )
    .to_string()
}

/// One CSV row; `label` must be an identifier (provider/policy), never content.
#[uniffi::export]
pub fn replay_csv_row(label: String, measurement: StepMeasurement) -> String {
    let outcome = measurement.outcome.replace([',', ' '], "");
    format!(
        "{label},{},{},{},{},{outcome},{},{},{},{},{},{},{},{},{},{},{},{},{},{},{},{},{},{},{},{},{}",
        measurement.session_id, measurement.step, measurement.settled, measurement.delivered, measurement.latency_ms,
        measurement.provider_ms, measurement.complete_sentences, measurement.sentences_sent,
        measurement.suggestions_visible, measurement.lost, measurement.regenerated, measurement.original_mismatches,
        measurement.rejected_no_op, measurement.rejected_protected_token, measurement.rejected_invalid_range,
        measurement.tokens_estimated, measurement.total_requests, measurement.total_tokens, measurement.total_cancelled,
        measurement.total_stale_dropped, measurement.total_timeouts, measurement.total_late_ignored,
        measurement.total_schema_violations, measurement.repair_attempted, measurement.total_repairs
    )
}
