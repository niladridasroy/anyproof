//! Reject-only guards on AI rewrites: a rewrite that changes a name, drops a hedge or quantifier, switches the
//! writer's spelling variant or date order, or pulls in text from a neighbouring sentence is not shown. A guard
//! never edits a rewrite; it returns the reason so rejections can be counted.

use std::collections::HashSet;

/// Words that qualify a claim; a rewrite must keep every one the original uses.
const HEDGES: [&str; 22] = [
    "at least", "at most", "roughly", "approximately", "about", "around", "probably", "possibly", "likely", "may",
    "might", "only", "almost", "nearly", "some", "most", "all", "none", "never", "always", "except", "unless",
];
const MONTHS: [&str; 12] = [
    "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november",
    "december",
];
/// British/American spelling pairs as suffix rewrites (British first).
const VARIANT_SUFFIXES: [(&str, &str); 12] = [
    ("isation", "ization"), ("ising", "izing"), ("ised", "ized"), ("ise", "ize"), ("ises", "izes"),
    ("our", "or"), ("ours", "ors"), ("tre", "ter"), ("tres", "ters"), ("yse", "yze"), ("ence", "ense"),
    ("ogue", "og"),
];
/// British/American pairs that no suffix rule covers (British first).
const VARIANT_WORDS: [(&str, &str); 22] = [
    ("programme", "program"), ("programmes", "programs"), ("grey", "gray"), ("cheque", "check"), ("cheques", "checks"),
    ("tyre", "tire"), ("tyres", "tires"), ("aluminium", "aluminum"), ("plough", "plow"), ("kerb", "curb"),
    ("draught", "draft"), ("pyjamas", "pajamas"), ("sceptical", "skeptical"), ("manoeuvre", "maneuver"),
    ("jewellery", "jewelry"), ("enrol", "enroll"), ("fulfil", "fulfill"), ("instalment", "installment"),
    ("skilful", "skillful"), ("ageing", "aging"), ("judgement", "judgment"), ("mould", "mold"),
];
/// British doubles the final l before these endings where American does not ("travelled", "traveled").
const DOUBLED_L_ENDINGS: [&str; 5] = ["lled", "lling", "ller", "llers", "llor"];
/// A neighbour's content words appearing in a rewrite but not in its own original; this many means the
/// rewrite is drawing on the neighbouring sentence.
const NEIGHBOUR_WORD_LIMIT: usize = 3;
const MIN_CONTENT_WORD_CHARS: usize = 4;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum GuardRejection {
    Name,
    Hedge,
    Dialect,
    Neighbour,
}

/// Which guards run. The session runs all of them; evaluation runs them one at a time to measure each.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct GuardSet {
    pub name: bool,
    pub hedge: bool,
    pub dialect: bool,
    pub neighbour: bool,
}

impl GuardSet {
    pub const ALL: GuardSet = GuardSet { name: true, hedge: true, dialect: true, neighbour: true };
    pub const NONE: GuardSet = GuardSet { name: false, hedge: false, dialect: false, neighbour: false };
}

/// The first guard that rejects `rewrite` of `original`, if any. `neighbours` are the adjacent sentences sent
/// in the same request.
pub fn guard_rejection(original: &str, rewrite: &str, neighbours: &[&str], guards: GuardSet) -> Option<GuardRejection> {
    if guards.name && changes_a_name(original, rewrite) {
        return Some(GuardRejection::Name);
    }
    if guards.hedge && drops_a_hedge(original, rewrite) {
        return Some(GuardRejection::Hedge);
    }
    if guards.dialect && (switches_spelling_variant(original, rewrite) || switches_date_order(original, rewrite)) {
        return Some(GuardRejection::Dialect);
    }
    if guards.neighbour && draws_on_a_neighbour(original, rewrite, neighbours) {
        return Some(GuardRejection::Neighbour);
    }
    None
}

fn words(text: &str) -> Vec<&str> {
    text.split(|character: char| !(character.is_alphanumeric() || character == '\'' || character == '-'))
        .map(|word| word.trim_matches(|character| character == '\'' || character == '-'))
        .filter(|word| !word.is_empty())
        .collect()
}

/// Capitalised words after the first word, and any word with a non-ASCII letter: names and their exact
/// spelling (accents included) must survive verbatim.
/// "API's" and "API" are the same name; only the possessive differs.
fn without_possessive(word: &str) -> &str {
    word.strip_suffix("'s").or_else(|| word.strip_suffix("\u{2019}s")).unwrap_or(word)
}

fn changes_a_name(original: &str, rewrite: &str) -> bool {
    let rewrite_words: HashSet<&str> = words(rewrite).into_iter().map(without_possessive).collect();
    words(original).iter().enumerate().any(|(index, word)| {
        let capitalised = word.chars().next().is_some_and(char::is_uppercase) && index > 0;
        let non_ascii = word.chars().any(|character| character.is_alphabetic() && !character.is_ascii());
        let month = MONTHS.contains(&word.to_lowercase().as_str());
        (capitalised || non_ascii) && !month && word.len() > 1 && !rewrite_words.contains(without_possessive(word))
    })
}

fn contains_phrase(text: &str, phrase: &str) -> bool {
    let lowered: Vec<String> = words(text).iter().map(|word| word.to_lowercase()).collect();
    let target: Vec<&str> = phrase.split(' ').collect();
    lowered.windows(target.len()).any(|window| window.iter().map(String::as_str).eq(target.iter().copied()))
}

fn drops_a_hedge(original: &str, rewrite: &str) -> bool {
    HEDGES.iter().any(|hedge| contains_phrase(original, hedge) && !contains_phrase(rewrite, hedge))
}

fn spelling_counterparts(word: &str) -> Vec<String> {
    let lowered = word.to_lowercase();
    let mut counterparts = Vec::new();
    for (british, american) in VARIANT_SUFFIXES {
        if let Some(stem) = lowered.strip_suffix(british) {
            counterparts.push(format!("{stem}{american}"));
        }
        if let Some(stem) = lowered.strip_suffix(american) {
            counterparts.push(format!("{stem}{british}"));
        }
    }
    for (british, american) in VARIANT_WORDS {
        if lowered == british {
            counterparts.push(american.to_string());
        } else if lowered == american {
            counterparts.push(british.to_string());
        }
    }
    for ending in DOUBLED_L_ENDINGS {
        if let Some(stem) = lowered.strip_suffix(ending) {
            counterparts.push(format!("{stem}{}", &ending[1..]));
        } else if let Some(stem) = lowered.strip_suffix(&ending[1..]) {
            if !stem.ends_with('l') {
                counterparts.push(format!("{stem}{ending}"));
            }
        }
    }
    counterparts
}

/// A word of the original replaced by its other-dialect spelling ("licence" to "license", "colour" to "color").
fn switches_spelling_variant(original: &str, rewrite: &str) -> bool {
    let rewrite_words: HashSet<String> = words(rewrite).iter().map(|word| word.to_lowercase()).collect();
    words(original).iter().any(|word| {
        word.len() > 3
            && !rewrite_words.contains(&word.to_lowercase())
            && spelling_counterparts(word).iter().any(|counterpart| rewrite_words.contains(counterpart))
    })
}

/// Day-month order ("14 November") switched to month-day ("November 14"), or the reverse.
fn switches_date_order(original: &str, rewrite: &str) -> bool {
    let orders = |text: &str| -> (bool, bool) {
        let lowered: Vec<String> = words(text).iter().map(|word| word.to_lowercase()).collect();
        let is_day = |word: &str| word.trim_end_matches(char::is_alphabetic).parse::<u8>().is_ok_and(|day| (1..=31).contains(&day));
        let mut day_month = false;
        let mut month_day = false;
        for pair in lowered.windows(2) {
            day_month |= is_day(&pair[0]) && MONTHS.contains(&pair[1].as_str());
            month_day |= MONTHS.contains(&pair[0].as_str()) && is_day(&pair[1]);
        }
        (day_month, month_day)
    };
    let (original_day_month, original_month_day) = orders(original);
    let (rewrite_day_month, rewrite_month_day) = orders(rewrite);
    (original_day_month && !original_month_day && rewrite_month_day && !rewrite_day_month)
        || (original_month_day && !original_day_month && rewrite_day_month && !rewrite_month_day)
}

fn content_words(text: &str) -> HashSet<String> {
    words(text).iter().filter(|word| word.chars().count() >= MIN_CONTENT_WORD_CHARS).map(|word| word.to_lowercase()).collect()
}

fn draws_on_a_neighbour(original: &str, rewrite: &str, neighbours: &[&str]) -> bool {
    let own = content_words(original);
    let added: HashSet<String> = content_words(rewrite).difference(&own).cloned().collect();
    neighbours.iter().any(|neighbour| added.intersection(&content_words(neighbour)).count() >= NEIGHBOUR_WORD_LIMIT)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn check(original: &str, rewrite: &str) -> Option<GuardRejection> {
        guard_rejection(original, rewrite, &[], GuardSet::ALL)
    }

    #[test]
    fn names_and_diacritics_must_survive_verbatim() {
        assert_eq!(check("Ana Lucía Pérez will cover for him.", "Ana Lucía Perez will cover for him."), Some(GuardRejection::Name));
        assert_eq!(check("We met Dr. Okafor at Mount Sinai.", "We met Dr. Okafor at Sinai."), Some(GuardRejection::Name));
        assert_eq!(check("Siobhan O'Neill have joined.", "Siobhan O'Neill has joined."), None);
        assert_eq!(check("The meeting is on Thursday in March.", "The meeting takes place on Thursday in March."), None);
        assert_eq!(check("The p95 latency of the checkout API have doubled.", "The checkout API's p95 latency has doubled."), None);
    }

    #[test]
    fn hedges_and_quantifiers_must_survive() {
        assert_eq!(check("Delivery happens at least once, so duplicates is possible.", "Delivery may happen more than once."), Some(GuardRejection::Hedge));
        assert_eq!(check("An increase of roughly 8 percent.", "An increase of 8 percent."), Some(GuardRejection::Hedge));
        assert_eq!(check("Only the admin role can deletes projects.", "Only the admin role can delete projects."), None);
    }

    #[test]
    fn spelling_variant_and_date_order_are_the_writers() {
        assert_eq!(check("We amortise the licence cost.", "We amortize the licence cost."), Some(GuardRejection::Dialect));
        assert_eq!(check("She travelled to the grey office.", "She traveled to the grey office."), Some(GuardRejection::Dialect));
        assert_eq!(check("The programme starts soon.", "The program starts soon."), Some(GuardRejection::Dialect));
        assert_eq!(check("The sky was grey today.", "The sky was gray today."), Some(GuardRejection::Dialect));
        assert_eq!(check("He traveled far.", "He travelled far."), Some(GuardRejection::Dialect));
        assert_eq!(check("We called them twice.", "We phoned them twice."), None);
        assert_eq!(check("The flight leaves on 14 November.", "The flight departs on November 14."), Some(GuardRejection::Dialect));
        assert_eq!(check("The color is nice.", "The color looks nice."), None);
        assert_eq!(check("It ships on 3 May.", "It will ship on 3 May."), None);
    }

    #[test]
    fn a_rewrite_built_from_the_next_sentence_is_rejected() {
        let neighbours = ["She say the trial results looks promising."];
        assert_eq!(
            guard_rejection("Okafor at Mount Sinai yesterday.", "She said the trial results look promising.", &neighbours, GuardSet { name: false, ..GuardSet::ALL }),
            Some(GuardRejection::Neighbour)
        );
        assert_eq!(guard_rejection("We was late.", "We were late.", &neighbours, GuardSet::ALL), None);
    }

    #[test]
    fn disabled_guards_never_reject() {
        assert_eq!(guard_rejection("Ana Pérez left.", "Ana Perez left.", &[], GuardSet::NONE), None);
    }
}
