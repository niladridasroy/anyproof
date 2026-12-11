//! Synthetic fixture paragraphs and scripted editing sessions for the session tests. Fixture text only;
//! measurements derived from them are counts and timings.

use crate::assist_replay::{ReplayScript, ReplayStep};

const PARAGRAPHS: [&[&str]; 8] = [
    &[
        "The report that was written by the team is very really long and it has a lot of parts.",
        "In order to finish it, we need to make a decision about the budget by 14 March.",
        "Sam he said the numbers was checked twice already.",
        "Please send your comments to @priya before the call at 10:30.",
        "Due to the fact that the venue is small, only 25 people can attend.",
        "I think that maybe we should possibly start earlier.",
    ],
    &[
        "Our new onboarding guide is basically kind of ready for review now.",
        "It explains how to run `make setup` and where to find the logs.",
        "There is a lot of steps that new people they often skip.",
        "The link is https://example.com/guide if you want to read it first.",
        "At this point in time we have not received any feedback from anyone.",
        "Thanks so much for all of your help with this \u{1F64F}.",
    ],
    &[
        "The shipment of 120 boxes was delayed because of the weather conditions that were bad.",
        "Customers which ordered before Friday will get there items next week.",
        "We are going to be refunding the delivery fee of 4.99 to everyone affected.",
        "It is important to note that this kind of delays is rare.",
        "If you have questions, reply to this message or contact @support.",
    ],
    &[
        "Me and my colleague has prepared a short summary of the quarter.",
        "Revenue grew by 8% compared to the previous quarter, which is good.",
        "However the costs also grew, mostly due to the hiring of new staff members.",
        "We would like to discuss about the plan for next year in the meeting.",
    ],
    &[
        "The app crashes when the user tap on the save button twice.",
        "This happens on version 2.3.1 but not on 2.3.0.",
        "A possible reason could maybe be the new cache that we added recently.",
        "I attached the log file and a screenshot \u{1F4CE}.",
        "Can someone who knows the code please take a look at it as soon as possible?",
    ],
    &[
        "Hi everyone, just a quick reminder about the team lunch on Thursday.",
        "We booked a table for 12 people at the place near the station.",
        "If you can not come, please let @lee know until Wednesday.",
        "The lunch it will be paid by the company so don't worry about it.",
    ],
    &[
        "The experiment results shows a clear improvement in accuracy.",
        "With the new settings, the error rate dropped from 12.5% to 9.1%.",
        "However, more tests is needed before we can make a final decision.",
        "The data is available at www.example.org/results for anyone interested.",
        "We will present the findings in the meeting next week.",
    ],
    &[
        "Thank you for you're email about the invoice.",
        "I have checked the amount and it is correct, it is 1,250 dollars.",
        "The payment will be made in the next few days by our finance team.",
        "Let me know if there is anything else that I can help you with.",
    ],
];

/// Replacement sentences used by the scripted edits, by paragraph.
const EDITS: [[&str; 4]; 3] = [
    [
        "We need a decision about the budget by 14 March to finish it.",
        "Please send comments to @priya before the 10:30 call.",
        "Please send your comments to @priya before our call at 10:30.",
        "The team's report is long and has many parts.",
    ],
    [
        "Our new onboarding guide is ready for review.",
        "At this point we have not received feedback from anyone.",
        "So far we have not received any feedback.",
        "It explains how to run `make setup` and where the logs are.",
    ],
    [
        "Customers who ordered before Friday will get their items next week.",
        "We will refund the delivery fee of 4.99 to everyone affected.",
        "We are refunding the 4.99 delivery fee to everyone affected.",
        "The shipment of 120 boxes was delayed by bad weather.",
    ],
];

const APPENDED: &str = "We will share another update on Monday.";

fn paragraph_text(sentences: &[String]) -> String {
    sentences.join(" ")
}

/// Per paragraph: paste, then edits with pauses: a settled edit, an edit followed by a short pause (the
/// request in flight is cancelled by the next edit), its correction, an edit at the start, an appended sentence.
#[uniffi::export]
pub fn stale_comparison_scripts(short_pause_ms: u32) -> Vec<ReplayScript> {
    EDITS
        .iter()
        .enumerate()
        .map(|(index, edits)| {
            let mut sentences: Vec<String> = PARAGRAPHS[index].iter().map(|sentence| sentence.to_string()).collect();
            let mut steps = vec![ReplayStep { text: paragraph_text(&sentences), pause_ms: 0, settle: true }];
            let plan: [(usize, &str, bool); 4] = [(1, edits[0], true), (3, edits[1], false), (3, edits[2], true), (0, edits[3], true)];
            for (position, replacement, settle) in plan {
                sentences[position] = replacement.to_string();
                let pause_ms = if settle { 0 } else { short_pause_ms };
                steps.push(ReplayStep { text: paragraph_text(&sentences), pause_ms, settle });
            }
            sentences.push(APPENDED.to_string());
            steps.push(ReplayStep { text: paragraph_text(&sentences), pause_ms: 0, settle: true });
            ReplayScript { session_id: format!("edit-session-{}", index + 1), steps }
        })
        .collect()
}

/// Every paragraph submitted once, for the fixture flow.
#[uniffi::export]
pub fn fixture_flow_scripts() -> Vec<ReplayScript> {
    PARAGRAPHS
        .iter()
        .enumerate()
        .map(|(index, sentences)| ReplayScript {
            session_id: format!("fixture-{}", index + 1),
            steps: vec![ReplayStep { text: sentences.join(" "), pause_ms: 0, settle: true }],
        })
        .collect()
}
