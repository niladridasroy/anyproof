//! Request budgets enforced in the core before each automatic request. Reaching a daily limit pauses
//! automatic AI with a visible reason; there is never a fallback to another provider.

use crate::assist_contract::PauseReason;
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct AssistBudget {
    pub daily_request_cap: u32,
    pub max_input_chars: u32,
    pub max_output_tokens: u32,
    pub daily_token_budget: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, uniffi::Record)]
pub struct BudgetUsage {
    pub requests_today: u32,
    pub tokens_today: u32,
    pub paused: Option<PauseReason>,
}

#[derive(Debug)]
pub struct BudgetCounter {
    budget: AssistBudget,
    day: u64,
    usage: BudgetUsage,
}

/// shortcut: UTC day index, not local midnight; use the host's local calendar day when budgets ship.
fn current_day() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |elapsed| elapsed.as_secs() / 86_400)
}

impl BudgetCounter {
    pub fn new(budget: AssistBudget) -> Self {
        Self { budget, day: current_day(), usage: BudgetUsage::default() }
    }

    pub fn budget(&self) -> AssistBudget {
        self.budget
    }

    pub fn usage(&self) -> BudgetUsage {
        self.usage
    }

    /// Checks the daily limits for one more request, resetting on a new day; records and returns the pause.
    pub fn admit(&mut self) -> Result<(), PauseReason> {
        self.roll_day(current_day());
        let reason = if self.usage.requests_today >= self.budget.daily_request_cap {
            Some(PauseReason::DailyRequestCap)
        } else if self.usage.tokens_today >= self.budget.daily_token_budget {
            Some(PauseReason::DailyTokenBudget)
        } else {
            None
        };
        self.usage.paused = reason;
        reason.map_or(Ok(()), Err)
    }

    pub fn record_request(&mut self) {
        self.usage.requests_today += 1;
    }

    pub fn record_tokens(&mut self, tokens: u32) {
        self.usage.tokens_today = self.usage.tokens_today.saturating_add(tokens);
    }

    fn roll_day(&mut self, day: u64) {
        if day != self.day {
            self.day = day;
            self.usage = BudgetUsage::default();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn budget(requests: u32, tokens: u32) -> AssistBudget {
        AssistBudget { daily_request_cap: requests, max_input_chars: 1_000, max_output_tokens: 100, daily_token_budget: tokens }
    }

    #[test]
    fn pauses_at_request_cap_then_resets_next_day() {
        let mut counter = BudgetCounter::new(budget(2, 10_000));
        for _ in 0..2 {
            assert_eq!(counter.admit(), Ok(()));
            counter.record_request();
        }
        assert_eq!(counter.admit(), Err(PauseReason::DailyRequestCap));
        assert_eq!(counter.usage().paused, Some(PauseReason::DailyRequestCap));
        counter.roll_day(counter.day + 1);
        assert_eq!(counter.admit(), Ok(()));
        assert_eq!(counter.usage().paused, None);
    }

    #[test]
    fn pauses_at_token_budget() {
        let mut counter = BudgetCounter::new(budget(200, 50));
        counter.record_tokens(50);
        assert_eq!(counter.admit(), Err(PauseReason::DailyTokenBudget));
    }
}
