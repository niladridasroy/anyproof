//! The contract check every range must pass before it leaves the core: inside the snapshot, on UTF-16
//! boundaries, holding exactly the claimed original text, and not an empty no-op. Ranges are never clamped.

/// Why a range or edit was rejected.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EditRejection {
    OutOfBounds,
    SplitsSurrogatePair,
    OriginalMismatch,
    EmptyNoOp,
}

/// Validates `[start, end)` of `snapshot_utf16` against `original`; `replacement` is only used for the no-op rule.
pub fn validate_range(snapshot_utf16: &[u16], start: u32, end: u32, original: &str, replacement: Option<&str>)
    -> Result<(), EditRejection> {
    let (start, end) = (start as usize, end as usize);
    if start > end || end > snapshot_utf16.len() {
        return Err(EditRejection::OutOfBounds);
    }
    if splits_surrogate(snapshot_utf16, start) || splits_surrogate(snapshot_utf16, end) {
        return Err(EditRejection::SplitsSurrogatePair);
    }
    if start == end && replacement.is_some_and(str::is_empty) {
        return Err(EditRejection::EmptyNoOp);
    }
    let at_range: Vec<u16> = original.encode_utf16().collect();
    if snapshot_utf16[start..end] != at_range[..] {
        return Err(EditRejection::OriginalMismatch);
    }
    Ok(())
}

/// True when `index` falls between the high and low halves of a surrogate pair.
fn splits_surrogate(units: &[u16], index: usize) -> bool {
    index > 0 && index < units.len() && (0xDC00..=0xDFFF).contains(&units[index]) && (0xD800..=0xDBFF).contains(&units[index - 1])
}

#[cfg(test)]
mod tests {
    use super::*;

    fn units(text: &str) -> Vec<u16> {
        text.encode_utf16().collect()
    }

    #[test]
    fn accepts_exact_replacement_insertion_and_deletion() {
        let snapshot = units("a \u{1F44D}\u{1F3FD} teh word");
        assert_eq!(validate_range(&snapshot, 7, 10, "teh", Some("the")), Ok(()));
        assert_eq!(validate_range(&snapshot, 6, 6, "", Some(",")), Ok(()));
        assert_eq!(validate_range(&snapshot, 6, 10, " teh", Some("")), Ok(()));
    }

    #[test]
    fn rejects_mismatch_bounds_surrogate_split_and_no_op() {
        let snapshot = units("a \u{1F44D}\u{1F3FD} teh word");
        assert_eq!(validate_range(&snapshot, 7, 10, "the", Some("x")), Err(EditRejection::OriginalMismatch));
        assert_eq!(validate_range(&snapshot, 7, 99, "teh", Some("x")), Err(EditRejection::OutOfBounds));
        assert_eq!(validate_range(&snapshot, 10, 7, "", Some("x")), Err(EditRejection::OutOfBounds));
        assert_eq!(validate_range(&snapshot, 3, 6, "", Some("x")), Err(EditRejection::SplitsSurrogatePair));
        assert_eq!(validate_range(&snapshot, 6, 6, "", Some("")), Err(EditRejection::EmptyNoOp));
    }
}
