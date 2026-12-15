//! Decides which sentences go to the AI and when: an answer cache keyed by sentence text, batching with nearby
//! context, an in-flight cap, cancellation and failure backoff. Pure: the session owns threads and the provider.

use crate::diagnostic::{Diagnostic, TextEdit};
use crate::sentence_segmenter::{ends_with_terminator, segment_sentences, Sentence};
use std::collections::{HashMap, HashSet, VecDeque};
use std::time::{Duration, Instant};

#[derive(Debug, Clone, PartialEq)]
pub enum SentenceAnswer {
    Clean,
    Rewrite { replacement: String, category: String },
}

#[derive(Debug, Clone, PartialEq)]
pub struct Batch {
    pub request_id: u64,
    pub lines: Vec<Sentence>,
    pub checked: Vec<usize>,
    // A queued batch is released after the text has moved on; its offsets belong to this text.
    pub snapshot: String,
    /// The revision of the text that built it.
    pub revision: u64,
}

#[derive(Debug, Clone, Copy)]
pub struct SchedulerConfig {
    pub max_input_chars: u32,
    pub in_flight_cap: usize,
    pub retry_after: Duration,
    pub complete_on_idle: bool,
}

#[derive(Debug, Default, PartialEq)]
pub struct Decision {
    pub send: Vec<Batch>,
    pub cancel: Vec<u64>,
    pub skipped_over_input_cap: u32,
}

#[derive(Debug, Default, PartialEq)]
pub struct Composed {
    pub diagnostics: Vec<Diagnostic>,
    pub answered: Vec<(u32, u32)>,
    pub waiting: u32,
    pub reused: u32,
}

pub struct SentenceScheduler {
    config: SchedulerConfig,
    next_request_id: Box<dyn FnMut() -> u64 + Send>,
    // Memory only and dropped with the scheduler: the key is the writer's sentence text.
    answers: HashMap<String, SentenceAnswer>,
    failed_at: HashMap<String, Instant>,
    in_flight: HashMap<u64, Vec<String>>,
    queued: VecDeque<Batch>,
    idle: bool,
    // Memory only: the last text seen, to find where the writer is editing.
    previous_text: String,
}

impl SentenceScheduler {
    pub fn new(config: SchedulerConfig, next_request_id: Box<dyn FnMut() -> u64 + Send>) -> Self {
        Self {
            config,
            next_request_id,
            answers: HashMap::new(),
            failed_at: HashMap::new(),
            in_flight: HashMap::new(),
            queued: VecDeque::new(),
            idle: false,
            previous_text: String::new(),
        }
    }

    pub fn on_text(&mut self, text: &str, idle: bool, now: Instant, revision: u64) -> Decision {
        self.idle = idle;
        let edit_end = edit_end(&self.previous_text, text);
        let text_utf16: Vec<u16> = text.encode_utf16().collect();
        self.previous_text = text.to_string();
        let sentences = segment_sentences(text);
        let present: HashSet<&str> = sentences.iter().map(|sentence| sentence.text.as_str()).collect();
        let mut decision = Decision::default();
        self.in_flight.retain(|request_id, texts| {
            let keep = texts.iter().any(|text| present.contains(text.as_str()));
            if !keep {
                decision.cancel.push(*request_id);
            }
            keep
        });
        decision.cancel.sort_unstable();
        self.queued.retain(|batch| checked_texts(batch).any(|text| present.contains(text)));
        let pending: HashSet<String> =
            self.in_flight.values().flatten().cloned().chain(self.queued.iter().flat_map(checked_texts).map(str::to_string)).collect();
        let eligible: Vec<usize> = self.eligible(&sentences).collect();
        let held: HashSet<usize> =
            if idle { HashSet::new() } else { eligible.iter().copied().filter(|&index| being_edited(&sentences[index], edit_end, &text_utf16)).collect() };
        // Never send more text than one request allowed before; an over-long sentence is settled as Clean.
        for &index in &eligible {
            let text = &sentences[index].text;
            if text.chars().count() > self.config.max_input_chars as usize && !self.answers.contains_key(text) {
                self.answers.insert(text.clone(), SentenceAnswer::Clean);
                decision.skipped_over_input_cap += 1;
            }
        }
        let mut chosen = HashSet::new();
        let to_send: Vec<usize> = eligible
            .iter()
            .copied()
            .filter(|&index| {
                let text = sentences[index].text.as_str();
                !self.answers.contains_key(text)
                    && !pending.contains(text)
                    && !self.failed_at.get(text).is_some_and(|failed| now < *failed + self.config.retry_after)
                    && !held.contains(&index)
                    && chosen.insert(text)
            })
            .collect();
        let context_candidates: Vec<usize> = eligible.iter().copied().filter(|index| !held.contains(index)).collect();
        for group in self.split_by_size(&sentences, &to_send) {
            let batch = self.batch_with_context(text, revision, &sentences, &group, &context_candidates);
            self.queued.push_back(batch);
        }
        decision.send = self.release();
        decision
    }

    pub fn on_answer(&mut self, request_id: u64, answers: Vec<(String, SentenceAnswer)>) -> Decision {
        for (text, answer) in answers {
            self.failed_at.remove(&text);
            self.answers.insert(text, answer);
        }
        self.in_flight.remove(&request_id);
        Decision { send: self.release(), ..Decision::default() }
    }

    pub fn on_failure(&mut self, request_id: u64, now: Instant) -> Decision {
        for text in self.in_flight.remove(&request_id).unwrap_or_default() {
            self.failed_at.insert(text, now);
        }
        Decision { send: self.release(), ..Decision::default() }
    }

    pub fn compose(&self, text: &str) -> Composed {
        let sentences = segment_sentences(text);
        let mut composed = Composed::default();
        for sentence in self.eligible(&sentences).map(|index| &sentences[index]) {
            let Some(answer) = self.answers.get(&sentence.text) else {
                // A failed sentence is not being checked until the backoff ends and it is sent again.
                let failed_and_idle = self.failed_at.contains_key(&sentence.text)
                    && !self.in_flight.values().flatten().any(|text| *text == sentence.text)
                    && !self.queued.iter().flat_map(checked_texts).any(|text| text == sentence.text);
                if !failed_and_idle {
                    composed.waiting += 1;
                }
                continue;
            };
            composed.reused += 1;
            composed.answered.push((sentence.utf16_start, sentence.utf16_end));
            if let SentenceAnswer::Rewrite { replacement, category } = answer {
                composed.diagnostics.push(Diagnostic {
                    utf16_start: sentence.utf16_start,
                    utf16_end: sentence.utf16_end,
                    original: sentence.text.clone(),
                    kind: format!("ai.{category}"),
                    message: String::new(),
                    edits: vec![TextEdit {
                        utf16_start: sentence.utf16_start,
                        utf16_end: sentence.utf16_end,
                        original: sentence.text.clone(),
                        replacement: replacement.clone(),
                    }],
                    rule_id: None,
                });
            }
        }
        composed
    }

    // Only the last sentence can be unfinished; it counts once the writer pauses in a field that wants that.
    fn eligible<'a>(&self, sentences: &'a [Sentence]) -> impl Iterator<Item = usize> + 'a {
        let last_counts = self.idle && self.config.complete_on_idle;
        let last = sentences.len().saturating_sub(1);
        (0..sentences.len()).filter(move |&index| sentences[index].complete || (index == last && last_counts))
    }

    fn split_by_size(&self, sentences: &[Sentence], to_send: &[usize]) -> Vec<Vec<usize>> {
        let mut groups: Vec<Vec<usize>> = Vec::new();
        let mut group_chars = 0;
        for &index in to_send {
            let chars = sentences[index].text.chars().count();
            match groups.last_mut() {
                Some(group) if group_chars + chars <= self.config.max_input_chars as usize => group.push(index),
                _ => {
                    groups.push(vec![index]);
                    group_chars = 0;
                }
            }
            group_chars += chars;
        }
        groups
    }

    // Context comes only from eligible sentences not being edited, so half-typed text is never sent.
    fn batch_with_context(&mut self, snapshot: &str, revision: u64, sentences: &[Sentence], group: &[usize], candidates: &[usize]) -> Batch {
        let distance = |index: usize| group.iter().map(|&checked| checked.abs_diff(index)).min().unwrap_or(usize::MAX);
        let mut context: Vec<usize> = candidates.iter().copied().filter(|index| !group.contains(index)).collect();
        context.sort_by_key(|&index| (distance(index), index));
        let mut total: usize = group.iter().map(|&index| sentences[index].text.chars().count()).sum();
        let mut included = group.to_vec();
        for index in context {
            total += sentences[index].text.chars().count();
            if total > self.config.max_input_chars as usize {
                break;
            }
            included.push(index);
        }
        included.sort_unstable();
        Batch {
            request_id: (self.next_request_id)(),
            snapshot: snapshot.to_string(),
            revision,
            lines: included.iter().map(|&index| sentences[index].clone()).collect(),
            checked: group.iter().map(|checked| included.binary_search(checked).expect("checked sentence is included")).collect(),
        }
    }

    fn release(&mut self) -> Vec<Batch> {
        let mut released = Vec::new();
        while self.in_flight.len() < self.config.in_flight_cap {
            let Some(batch) = self.queued.pop_front() else { break };
            self.in_flight.insert(batch.request_id, checked_texts(&batch).map(str::to_string).collect());
            released.push(batch);
        }
        released
    }
}

/// UTF-16 offset in `text` where the region that differs from `previous` ends.
fn edit_end(previous: &str, text: &str) -> u32 {
    let previous: Vec<u16> = previous.encode_utf16().collect();
    let current: Vec<u16> = text.encode_utf16().collect();
    let prefix = previous.iter().zip(&current).take_while(|(old, new)| old == new).count();
    let room = previous.len().min(current.len()) - prefix;
    let suffix = previous.iter().rev().zip(current.iter().rev()).take(room).take_while(|(old, new)| old == new).count();
    (current.len() - suffix) as u32
}

// Each keystroke inside a sentence makes new uncached text, so it waits for a pause; typing its terminator finishes it.
// A space typed after an unfinished line is trimmed off the sentence, so that line is still being typed.
fn being_edited(sentence: &Sentence, edit_end: u32, text_utf16: &[u16]) -> bool {
    let (start, end) = (sentence.utf16_start, sentence.utf16_end);
    if start >= edit_end || ends_with_terminator(&sentence.text) && edit_end >= end {
        return false;
    }
    edit_end <= end
        || String::from_utf16_lossy(&text_utf16[end as usize..edit_end as usize]).chars().all(|gap| gap.is_whitespace() && gap != '\n')
}

fn checked_texts(batch: &Batch) -> impl Iterator<Item = &str> {
    batch.checked.iter().map(|&position| batch.lines[position].text.as_str())
}

#[cfg(test)]
mod tests {
    use super::*;

    const SECOND: Duration = Duration::from_secs(1);

    fn config(max_input_chars: u32, complete_on_idle: bool) -> SchedulerConfig {
        SchedulerConfig { max_input_chars, in_flight_cap: 3, retry_after: Duration::from_secs(10), complete_on_idle }
    }

    fn scheduler(config: SchedulerConfig) -> SentenceScheduler {
        let mut counter = 0;
        SentenceScheduler::new(config, Box::new(move || {
            counter += 1;
            counter
        }))
    }

    fn checked(batch: &Batch) -> Vec<&str> {
        batch.checked.iter().map(|&position| batch.lines[position].text.as_str()).collect()
    }

    fn lines(batch: &Batch) -> Vec<&str> {
        batch.lines.iter().map(|sentence| sentence.text.as_str()).collect()
    }

    fn rewrite(text: &str, replacement: &str) -> (String, SentenceAnswer) {
        (text.to_string(), SentenceAnswer::Rewrite { replacement: replacement.to_string(), category: "grammar".to_string() })
    }

    #[test]
    fn a_finished_sentence_is_sent_at_once() {
        let mut scheduler = scheduler(config(1_000, true));
        let decision = scheduler.on_text("We was happy. And", false, Instant::now(), 0);
        assert_eq!(decision.send.len(), 1);
        assert_eq!(checked(&decision.send[0]), ["We was happy."]);
    }

    #[test]
    fn an_unfinished_sentence_is_sent_only_when_idle_in_messaging() {
        let now = Instant::now();
        let mut messaging = scheduler(config(1_000, true));
        assert!(messaging.on_text("We was happy", false, now, 0).send.is_empty());
        let decision = messaging.on_text("We was happy", true, now, 0);
        assert_eq!(checked(&decision.send[0]), ["We was happy"]);
        let mut document = scheduler(config(1_000, false));
        assert!(document.on_text("We was happy", true, now, 0).send.is_empty());
    }

    #[test]
    fn an_unchanged_sentence_is_not_sent_again() {
        let now = Instant::now();
        let mut scheduler = scheduler(config(1_000, true));
        let request_id = scheduler.on_text("We was happy.", false, now, 0).send[0].request_id;
        assert_eq!(scheduler.on_text("We was happy.", false, now, 0), Decision::default());
        scheduler.on_answer(request_id, vec![rewrite("We was happy.", "We were happy.")]);
        assert_eq!(scheduler.on_text("We was happy.", false, now, 0), Decision::default());
        let composed = scheduler.compose("We was happy.");
        assert_eq!((composed.waiting, composed.reused), (0, 1));
    }

    #[test]
    fn new_sentences_go_out_together_with_the_rest_as_context() {
        let now = Instant::now();
        let mut scheduler = scheduler(config(1_000, true));
        let request_id = scheduler.on_text("A.", false, now, 0).send[0].request_id;
        scheduler.on_answer(request_id, vec![("A.".to_string(), SentenceAnswer::Clean)]);
        let decision = scheduler.on_text("A. B. C.", false, now, 0);
        assert_eq!(decision.send.len(), 1);
        assert_eq!(checked(&decision.send[0]), ["B.", "C."]);
        assert_eq!(lines(&decision.send[0]), ["A.", "B.", "C."]);
    }

    #[test]
    fn typing_in_another_sentence_does_not_cancel() {
        let now = Instant::now();
        let mut scheduler = scheduler(config(1_000, true));
        scheduler.on_text("A. B.", false, now, 0);
        let decision = scheduler.on_text("A. B. C", false, now, 0);
        assert!(decision.cancel.is_empty());
        let decision = scheduler.on_text("A. B. Cee.", false, now, 0);
        assert!(decision.cancel.is_empty());
        assert_eq!(checked(&decision.send[0]), ["Cee."]);
    }

    #[test]
    fn deleting_the_sentence_cancels_its_request() {
        let now = Instant::now();
        let mut scheduler = scheduler(config(1_000, true));
        let request_id = scheduler.on_text("We was happy.", false, now, 0).send[0].request_id;
        assert_eq!(scheduler.on_text("", false, now, 0).cancel, [request_id]);
    }

    #[test]
    fn an_answer_for_a_sentence_edited_meanwhile_is_cached_but_not_shown() {
        let now = Instant::now();
        let mut scheduler = scheduler(config(1_000, true));
        let request_id = scheduler.on_text("We was happy.", false, now, 0).send[0].request_id;
        scheduler.on_text("We were happy.", false, now, 0);
        scheduler.on_answer(request_id, vec![rewrite("We was happy.", "We were happy.")]);
        assert!(scheduler.compose("We were happy.").diagnostics.is_empty());
        assert_eq!(scheduler.compose("We was happy.").diagnostics.len(), 1);
    }

    #[test]
    fn a_repeated_sentence_is_sent_once_and_answered_at_both_places() {
        let now = Instant::now();
        let mut scheduler = scheduler(config(1_000, true));
        let text = "We was happy. We was happy.";
        let decision = scheduler.on_text(text, false, now, 0);
        assert_eq!(checked(&decision.send[0]), ["We was happy."]);
        scheduler.on_answer(decision.send[0].request_id, vec![rewrite("We was happy.", "We were happy.")]);
        let spans: Vec<(u32, u32)> =
            scheduler.compose(text).diagnostics.iter().map(|diagnostic| (diagnostic.utf16_start, diagnostic.utf16_end)).collect();
        assert_eq!(spans, [(0, 13), (14, 27)]);
    }

    #[test]
    fn a_long_paste_queues_beyond_three_requests() {
        let now = Instant::now();
        let text: Vec<String> = (1..=20).map(|number| format!("Sentence {number:02}.")).collect();
        let mut scheduler = scheduler(config(60, true));
        let paste = text.join(" ");
        let decision = scheduler.on_text(&paste, false, now, 0);
        assert_eq!(decision.send.len(), 3);
        assert!(decision.send.iter().all(|batch| batch.checked.len() == 5));
        let released = scheduler.on_answer(decision.send[0].request_id, Vec::new());
        assert_eq!(released.send.len(), 1);
        assert_eq!(checked(&released.send[0]), &text[15..]);
        assert_eq!(released.send[0].snapshot, paste);
    }

    #[test]
    fn an_over_long_sentence_is_never_sent_and_is_counted() {
        let now = Instant::now();
        let mut scheduler = scheduler(config(20, true));
        let text = "This sentence is far too long to send.";
        let decision = scheduler.on_text(text, false, now, 0);
        assert_eq!(decision.skipped_over_input_cap, 1);
        assert!(decision.send.is_empty());
        assert_eq!(scheduler.compose(text).waiting, 0);
        let again = scheduler.on_text(text, false, now, 0);
        assert_eq!(again, Decision::default());
    }

    #[test]
    fn a_failed_sentence_waits_for_the_backoff() {
        let now = Instant::now();
        let mut scheduler = scheduler(config(1_000, true));
        let request_id = scheduler.on_text("We was happy.", false, now, 0).send[0].request_id;
        scheduler.on_failure(request_id, now);
        assert!(scheduler.on_text("We was happy.", false, now + 9 * SECOND, 0).send.is_empty());
        assert_eq!(scheduler.on_text("We was happy.", false, now + 10 * SECOND, 0).send.len(), 1);
    }

    #[test]
    fn a_failed_sentence_is_not_waiting_until_it_is_resent() {
        let now = Instant::now();
        let mut scheduler = scheduler(config(1_000, true));
        let text = "We was happy.";
        let request_id = scheduler.on_text(text, false, now, 0).send[0].request_id;
        assert_eq!(scheduler.compose(text).waiting, 1);
        scheduler.on_failure(request_id, now);
        assert_eq!(scheduler.compose(text).waiting, 0);
        assert_eq!(scheduler.on_text(text, false, now + 10 * SECOND, 0).send.len(), 1);
        assert_eq!(scheduler.compose(text).waiting, 1);
    }

    fn answer_all_clean(scheduler: &mut SentenceScheduler, text: &str, now: Instant) {
        for batch in scheduler.on_text(text, true, now, 0).send {
            let answers = checked(&batch).into_iter().map(|text| (text.to_string(), SentenceAnswer::Clean)).collect();
            scheduler.on_answer(batch.request_id, answers);
        }
    }

    #[test]
    fn editing_a_middle_sentence_sends_nothing_until_idle() {
        let now = Instant::now();
        let mut scheduler = scheduler(config(1_000, false));
        answer_all_clean(&mut scheduler, "Start here. We was happy. End here.", now);
        for edited in ["Start here. We was v happy. End here.", "Start here. We was ve happy. End here.", "Start here. We was very happy. End here."] {
            assert!(scheduler.on_text(edited, false, now, 0).send.is_empty(), "sent while typing: {edited}");
        }
        let decision = scheduler.on_text("Start here. We was very happy. End here.", true, now, 0);
        assert_eq!(checked(&decision.send[0]), ["We was very happy."]);
    }

    #[test]
    fn typing_the_full_stop_sends_the_sentence_at_once() {
        let now = Instant::now();
        let mut scheduler = scheduler(config(1_000, false));
        answer_all_clean(&mut scheduler, "Start here. End here.", now);
        assert!(scheduler.on_text("Start here. We was happy End here.", false, now, 0).send.is_empty());
        let decision = scheduler.on_text("Start here. We was happy. End here.", false, now, 0);
        assert_eq!(checked(&decision.send[0]), ["We was happy."]);
    }

    #[test]
    fn a_line_above_a_signature_waits_for_idle_while_edited() {
        let now = Instant::now();
        let mut scheduler = scheduler(config(1_000, false));
        answer_all_clean(&mut scheduler, "Thanks\nBest, N", now);
        assert!(scheduler.on_text("Thanks f\nBest, N", false, now, 0).send.is_empty());
        assert!(scheduler.on_text("Thanks fo\nBest, N", false, now, 0).send.is_empty());
        for typed in ["Thanks fo ", "Thanks fo b", "Thanks fo bar", "Thanks fo bar ", "Thanks fo bar baz "] {
            assert!(scheduler.on_text(&format!("{typed}\nBest, N"), false, now, 0).send.is_empty(), "sent while typing: {typed:?}");
        }
        let decision = scheduler.on_text("Thanks fo bar baz \nBest, N", true, now, 0);
        assert_eq!(decision.send.len(), 1);
        assert_eq!(checked(&decision.send[0]), ["Thanks fo bar baz"]);
        assert!(scheduler.on_text("Thanks fo bar baz \nBest, N", true, now, 0).send.is_empty());
    }

    #[test]
    fn a_sentence_being_edited_is_not_sent_as_context() {
        let now = Instant::now();
        let mut scheduler = scheduler(config(1_000, false));
        answer_all_clean(&mut scheduler, "Start here. End here.", now);
        let decision = scheduler.on_text("One. Start herx. End here.", false, now, 0);
        assert_eq!(lines(&decision.send[0]), ["One.", "End here."]);
    }

    #[test]
    fn a_paste_of_whole_sentences_sends_them_at_once() {
        let now = Instant::now();
        let mut scheduler = scheduler(config(1_000, false));
        answer_all_clean(&mut scheduler, "Start here.", now);
        let decision = scheduler.on_text("One. Two. Thr Start here.", false, now, 0);
        assert_eq!(checked(&decision.send[0]), ["One.", "Two."]);
    }

    #[test]
    fn context_excludes_the_unfinished_fragment() {
        let now = Instant::now();
        let mut scheduler = scheduler(config(1_000, true));
        answer_all_clean(&mut scheduler, "Start here.", now);
        let decision = scheduler.on_text("Start here. We was happy. And the", false, now, 0);
        assert_eq!(lines(&decision.send[0]), ["Start here.", "We was happy."]);
    }

    #[test]
    fn compose_places_rewrites_at_current_offsets() {
        let now = Instant::now();
        let mut scheduler = scheduler(config(1_000, true));
        let request_id = scheduler.on_text("We was happy.", false, now, 0).send[0].request_id;
        scheduler.on_answer(request_id, vec![rewrite("We was happy.", "We were happy.")]);
        let composed = scheduler.compose("Hi. We was happy.");
        let diagnostic = &composed.diagnostics[0];
        assert_eq!((diagnostic.utf16_start, diagnostic.utf16_end), (4, 17));
        assert_eq!(diagnostic.kind, "ai.grammar");
        assert_eq!(diagnostic.edits[0].replacement, "We were happy.");
        assert_eq!(composed.answered, [(4, 17)]);
        assert_eq!(composed.waiting, 1);
    }
}
