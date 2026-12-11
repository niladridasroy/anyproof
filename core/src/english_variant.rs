//! The writer's English: which spellings the grammar checker accepts and which one the AI is told to write.

use harper_core::Dialect;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum EnglishVariant {
    American,
    British,
    Canadian,
    Australian,
    Indian,
}

impl EnglishVariant {
    pub fn dialect(self) -> Dialect {
        match self {
            EnglishVariant::American => Dialect::American,
            EnglishVariant::British => Dialect::British,
            EnglishVariant::Canadian => Dialect::Canadian,
            EnglishVariant::Australian => Dialect::Australian,
            EnglishVariant::Indian => Dialect::Indian,
        }
    }

    /// The sentence appended to every AI request's instructions.
    pub fn instruction(self) -> &'static str {
        match self {
            EnglishVariant::American => "Write in American English spelling and conventions.",
            EnglishVariant::British => {
                "Write in British English: keep British spelling (colour, organise, travelled, programme) and day-month dates."
            }
            EnglishVariant::Canadian => {
                "Write in Canadian English: keep Canadian spelling (colour, centre, travelled, organize)."
            }
            EnglishVariant::Australian => {
                "Write in Australian English: keep Australian spelling (colour, organise, travelled, programme) and day-month dates."
            }
            EnglishVariant::Indian => {
                "Write in Indian English: keep British-style spelling (colour, organise, travelled, programme) and day-month dates."
            }
        }
    }
}

/// Instructions with the writer's variant added; with no variant set they are unchanged.
pub fn with_variant(instructions: String, variant: Option<EnglishVariant>) -> String {
    match variant {
        Some(variant) => format!("{instructions} {} Never change a word's spelling to another variant.", variant.instruction()),
        None => instructions,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn variant_sentence_is_appended_only_when_set() {
        assert_eq!(with_variant("Fix.".into(), None), "Fix.");
        let british = with_variant("Fix.".into(), Some(EnglishVariant::British));
        assert!(british.starts_with("Fix. Write in British English"));
        assert!(british.ends_with("Never change a word's spelling to another variant."));
    }
}
