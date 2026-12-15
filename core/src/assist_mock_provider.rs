//! Deterministic provider for tests: fixed latency that honours cancel,
//! and a rewrite for every sentence whose character count is not a multiple of 3.

use crate::assist_contract::*;
use std::collections::HashSet;
use std::sync::{Condvar, Mutex};
use std::time::{Duration, Instant};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MockBehaviour {
    Normal,
    IgnoreCancel,
    UnknownSentenceId,
    Fail(ProviderError),
}

pub struct DeterministicMockProvider {
    latency: Duration,
    behaviour: MockBehaviour,
    cancelled: Mutex<HashSet<u64>>,
    cancel_arrived: Condvar,
}

impl DeterministicMockProvider {
    pub fn new(latency_ms: u64, behaviour: MockBehaviour) -> Self {
        Self { latency: Duration::from_millis(latency_ms), behaviour, cancelled: Mutex::default(), cancel_arrived: Condvar::new() }
    }

    pub fn cancelled_requests(&self) -> HashSet<u64> {
        self.cancelled.lock().expect("mock lock poisoned").clone()
    }

    pub fn rewrite_for(text: &str) -> Option<String> {
        (text.chars().count() % 3 != 0).then(|| format!("Revised: {text}"))
    }

    /// Waits out the latency; true if `request_id` was cancelled meanwhile and cancel is honoured.
    fn wait_latency(&self, request_id: u64) -> bool {
        let deadline = Instant::now() + self.latency;
        let mut cancelled = self.cancelled.lock().expect("mock lock poisoned");
        while let Some(remaining) = deadline.checked_duration_since(Instant::now()) {
            if cancelled.contains(&request_id) && self.behaviour != MockBehaviour::IgnoreCancel {
                return true;
            }
            cancelled = self.cancel_arrived.wait_timeout(cancelled, remaining).expect("mock lock poisoned").0;
        }
        false
    }
}

impl AssistProvider for DeterministicMockProvider {
    fn provider_id(&self) -> String {
        "mock".to_string()
    }

    fn generate(&self, request: AssistRequest) -> Result<AssistResponse, ProviderError> {
        if self.wait_latency(request.correlation.request_id) {
            return Err(ProviderError::Cancelled);
        }
        if let MockBehaviour::Fail(error) = self.behaviour {
            return Err(error);
        }
        let mut items: Vec<AssistItem> = request
            .sentences
            .iter()
            .filter(|sentence| !sentence.is_context)
            .map(|sentence| AssistItem {
                sentence_id: sentence.sentence_id,
                rewrite: Self::rewrite_for(&sentence.text),
                category: "clarity".to_string(),
            })
            .collect();
        if self.behaviour == MockBehaviour::UnknownSentenceId {
            items.push(AssistItem { sentence_id: 999, rewrite: None, category: "clarity".to_string() });
        }
        Ok(AssistResponse { model: "mock-1".to_string(), items, input_tokens: None, output_tokens: None })
    }

    fn cancel(&self, request_id: u64) {
        self.cancelled.lock().expect("mock lock poisoned").insert(request_id);
        self.cancel_arrived.notify_all();
    }
}

/// The mock with cancel honoured, for host-side tests.
#[uniffi::export]
pub fn deterministic_mock_provider(latency_ms: u64) -> std::sync::Arc<dyn AssistProvider> {
    std::sync::Arc::new(DeterministicMockProvider::new(latency_ms, MockBehaviour::Normal))
}
