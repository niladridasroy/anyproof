//! One scheduled batch on its own thread: the budget check, the provider call with its timeout and cancel, the
//! per-sentence answers from the mapped response, and the one repair attempt after a structure violation.

use crate::assist_contract::*;
use crate::assist_guards::GuardSet;
use crate::assist_mapping::{map_suggestions, StructureViolation, SuggestionVerdict, CHARS_PER_TOKEN};
use crate::assist_scheduler::{Batch, SentenceAnswer};
use crate::assist_session::{CallOutcome, Shared, NEXT_REQUEST_ID};
use crate::english_variant::with_variant;
use std::collections::HashSet;
use std::sync::atomic::Ordering;
use std::sync::mpsc::Receiver;
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

enum Attempt {
    Answered(AssistResult, Vec<(String, SentenceAnswer)>),
    Failed(AssistResult),
    /// Failed structure validation (None: the provider itself reported a schema violation).
    Rejected(AssistResult, Option<StructureViolation>),
    Cancelled,
}

fn estimate_tokens(chars: usize) -> u32 {
    (chars as u32).div_ceil(CHARS_PER_TOKEN)
}

/// Every checked sentence gets an answer: a rewrite that reached `Shown` is a Rewrite, anything else is Clean.
fn sentence_answers(batch: &Batch, items: &[AssistItem], verdicts: &[(u32, SuggestionVerdict)]) -> Vec<(String, SentenceAnswer)> {
    let shown: HashSet<u32> =
        verdicts.iter().filter(|(_, verdict)| *verdict == SuggestionVerdict::Shown).map(|(sentence_id, _)| *sentence_id).collect();
    batch
        .checked
        .iter()
        .enumerate()
        .map(|(sentence_id, &position)| {
            let answer = items
                .iter()
                .find(|item| item.sentence_id as usize == sentence_id && shown.contains(&item.sentence_id))
                .and_then(|item| {
                    let replacement = item.rewrite.as_deref()?.trim().to_string();
                    Some(SentenceAnswer::Rewrite { replacement, category: item.category.clone() })
                })
                .unwrap_or(SentenceAnswer::Clean);
            (batch.lines[position].text.clone(), answer)
        })
        .collect()
}

impl Shared {
    pub(crate) fn run_batch(self: &Arc<Self>, batch: Batch, outcomes: Receiver<CallOutcome>) {
        let revision = {
            let mut state = self.lock();
            if !state.in_flight.contains_key(&batch.request_id) {
                return;
            }
            if let Err(reason) = state.budget.admit() {
                state.counts.paused += 1;
                let mut paused = self.envelope(0, batch.request_id, String::new(), AssistOutcome::Paused { reason });
                paused.sent_for_revision = batch.revision;
                let actions = self.finish(&mut state, batch.request_id, paused, None);
                drop(state);
                return self.run(actions);
            }
            state.budget.record_request();
            state.counts.requests += 1;
            state.counts.sentences_sent += batch.checked.len() as u64;
            state.latest
        };
        let sentences: Vec<AssistSentence> = batch
            .lines
            .iter()
            .enumerate()
            .map(|(position, sentence)| {
                let sentence_id = batch.checked.iter().position(|&checked| checked == position);
                AssistSentence { sentence_id: sentence_id.unwrap_or_default() as u32, text: sentence.text.clone(), is_context: sentence_id.is_none() }
            })
            .collect();
        let line_chars: usize = batch.lines.iter().map(|sentence| sentence.text.chars().count()).sum();
        let mut instructions = with_variant(assist_instructions(self.config.task), self.config.english_variant);
        let mut spent = (0u32, 0u32, false);
        let mut repaired = false;
        loop {
            let call_id = if repaired { NEXT_REQUEST_ID.fetch_add(1, Ordering::Relaxed) } else { batch.request_id };
            let input_estimate = estimate_tokens(instructions.chars().count() + line_chars);
            let request = AssistRequest {
                correlation: AssistCorrelation { field_id: self.config.field_id.clone(), revision, request_id: call_id },
                task: self.config.task,
                instructions: instructions.clone(),
                sentences: sentences.clone(),
                max_output_tokens: self.config.budget.max_output_tokens,
            };
            let (mut result, answers, violation) = match self.attempt(request, &batch, input_estimate, &outcomes) {
                Attempt::Cancelled => return,
                Attempt::Answered(result, answers) => (result, Some(answers), None),
                Attempt::Failed(result) => (result, None, None),
                Attempt::Rejected(result, violation) => (result, None, Some(violation)),
            };
            result.input_tokens += spent.0;
            result.output_tokens += spent.1;
            result.tokens_estimated |= spent.2;
            result.repair_attempted = repaired;
            result.sentences_sent = batch.checked.len() as u32;
            result.sent_for_revision = batch.revision;
            let mut state = self.lock();
            if !state.in_flight.contains_key(&batch.request_id) {
                state.counts.cancelled += 1;
                return;
            }
            if let Some(violation) = violation {
                if !repaired && state.budget.admit().is_ok() {
                    state.budget.record_request();
                    state.counts.requests += 1;
                    state.counts.repairs += 1;
                    drop(state);
                    spent = (result.input_tokens, result.output_tokens, result.tokens_estimated);
                    let repair = repair_instructions(self.config.task, violation, batch.checked.len());
                    instructions = with_variant(repair, self.config.english_variant);
                    repaired = true;
                    continue;
                }
                state.counts.schema_violations += 1;
            }
            let actions = self.finish(&mut state, batch.request_id, result, answers);
            drop(state);
            return self.run(actions);
        }
    }

    /// One provider call: points the batch's cancel at it, waits up to the timeout, maps the response against the
    /// batch's own text and records its tokens. A structure violation is returned for the caller to repair.
    fn attempt(self: &Arc<Self>, request: AssistRequest, batch: &Batch, input_estimate: u32, outcomes: &Receiver<CallOutcome>) -> Attempt {
        let call_id = request.correlation.request_id;
        let max_output_tokens = request.max_output_tokens;
        let outcome_sender = {
            let mut state = self.lock();
            let Some(in_flight) = state.in_flight.get_mut(&batch.request_id) else { return Attempt::Cancelled };
            in_flight.call_id = call_id;
            in_flight.outcome.clone()
        };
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
        let outcome = outcomes.recv_timeout(Duration::from_millis(u64::from(self.config.timeout_ms)));
        let mut state = self.lock();
        let mut violation = None;
        let mut answers = None;
        let mut result = match outcome {
            Ok(CallOutcome::Cancelled) => {
                state.counts.cancelled += 1;
                state.budget.record_tokens(input_estimate);
                state.counts.tokens += u64::from(input_estimate);
                return Attempt::Cancelled;
            }
            Err(_) => {
                state.counts.timeouts += 1;
                drop(state);
                self.provider.cancel(call_id);
                state = self.lock();
                self.envelope(0, call_id, String::new(), AssistOutcome::TimedOut)
            }
            Ok(CallOutcome::Response(Err(ProviderError::SchemaViolation), _)) => {
                violation = Some(None);
                self.envelope(0, call_id, String::new(), AssistOutcome::SchemaViolation)
            }
            Ok(CallOutcome::Response(Err(error), _)) => {
                state.counts.provider_failures += 1;
                self.envelope(0, call_id, String::new(), AssistOutcome::ProviderFailed { error })
            }
            Ok(CallOutcome::Response(Ok(response), elapsed)) => {
                let mut result = self.envelope(0, call_id, response.model.clone(), AssistOutcome::Completed);
                result.provider_ms = elapsed;
                let output_chars: usize = response
                    .items
                    .iter()
                    .map(|item| item.category.len() + item.rewrite.as_deref().map_or(0, |rewrite| rewrite.chars().count()))
                    .sum();
                result.tokens_estimated = response.input_tokens.is_none() || response.output_tokens.is_none();
                result.output_tokens = response.output_tokens.unwrap_or_else(|| estimate_tokens(output_chars));
                match map_suggestions(&batch.snapshot, &batch.lines, &batch.checked, &response.items, max_output_tokens, GuardSet::ALL) {
                    Ok(mapped) => {
                        result.rejected_no_op = mapped.rejected_no_op;
                        result.rejected_protected_token = mapped.rejected_protected_token;
                        result.rejected_invalid_range = mapped.rejected_invalid_range;
                        result.rejected_name = mapped.rejected_name;
                        result.rejected_hedge = mapped.rejected_hedge;
                        result.rejected_dialect = mapped.rejected_dialect;
                        result.rejected_neighbour = mapped.rejected_neighbour;
                        answers = Some(sentence_answers(batch, &response.items, &mapped.verdicts));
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
        match (violation, answers) {
            (Some(structure), _) => Attempt::Rejected(result, structure),
            (None, Some(answers)) => Attempt::Answered(result, answers),
            (None, None) => Attempt::Failed(result),
        }
    }
}
